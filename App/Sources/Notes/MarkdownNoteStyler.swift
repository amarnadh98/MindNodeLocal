import AppKit

/// The live Markdown styling for note text (F-CNT-1, SPEC §8.3): the
/// stored value stays plain CommonMark/GFM text, while the editor draws
/// it Bear/Craft-like — headings, bold, italic, inline code, fenced
/// code, quotes, task lists, bullets and links are styled in place and
/// the syntax markers are dimmed rather than removed. Keeping the
/// markup visible means the character/cursor mapping never drifts
/// (robustness over a hiding pass), and the same text is what saves.
///
/// Pure attribute work: the styler never changes characters and never
/// touches the selection. The regexes are compiled once (the old code
/// recompiled six per keystroke) and typing restyles only the edited
/// paragraph(s), expanded to the enclosing fenced code block, instead
/// of the whole document.
enum MarkdownNoteStyler {
    static let baseFontSize: CGFloat = 13

    /// One compiled pattern per Markdown construct (`NSRegularExpression`
    /// is immutable and Sendable), compiled once instead of per keystroke.
    private static let linkRegex = compiled(
        #"\[([^\]\n]*)\]\(([^)\n]+)\)"#)
    private static let codeSpanRegex = compiled(#"(?<!`)`([^`\n]+)`(?!`)"#)
    private static let boldRegex = compiled(
        #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#)
    private static let italicStarRegex = compiled(
        #"(?<!\*)\*(?!\*)(?=\S)(.+?)(?<=\S)\*(?!\*)"#)
    private static let italicUnderscoreRegex = compiled(
        #"(?<!_)_(?!_)(?=\S)(.+?)(?<=\S)_(?!_)"#)
    private static let strikethroughRegex = compiled(
        #"~~(?=\S)(.+?)(?<=\S)~~"#)

    private static func compiled(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            // A compile-time constant pattern can only fail in development.
            preconditionFailure("invalid Markdown note pattern: \(pattern)")
        }
    }

    /// The editor's base attributes (one font, one text colour and the
    /// line rhythm every block starts from).
    static func baseAttributes() -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 1.5
        paragraph.paragraphSpacing = 4
        return [
            .font: NSFont.systemFont(ofSize: baseFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
    }

    /// Applies the full Markdown style over `storage` (open, revert,
    /// programmatic replace).
    static func apply(to storage: NSTextStorage) {
        apply(to: storage, editedRange: nil)
    }

    /// Applies the Markdown style over the paragraph(s) `editedRange`
    /// touches (typing), or the whole storage when it is nil/unknown.
    /// A fenced code block is always restyled as a unit so the block's
    /// monospaced face and background never split at the edit.
    static func apply(to storage: NSTextStorage, editedRange: NSRange?) {
        guard storage.length > 0 else { return }
        let text = storage.string as NSString
        let range =
            editedRange.map { restyleRange(for: $0, in: text) }
            ?? NSRange(location: 0, length: text.length)
        guard range.length > 0 else { return }
        storage.beginEditing()
        storage.setAttributes(baseAttributes(), range: range)
        styleBlocks(in: storage, range: range)
        styleInline(in: storage, range: range)
        storage.endEditing()
    }

    /// The attributes a caret on the line containing `location` should
    /// type with (headings stay headings, code stays monospaced). Link
    /// and underline runs are dropped so typing next to a URL never
    /// extends the link.
    static func typingAttributes(for storage: NSTextStorage, at location: Int) -> [NSAttributedString.Key: Any] {
        guard let attributes = attributes(at: location, in: storage) else {
            return baseAttributes()
        }
        let fallback = baseAttributes()
        var typing: [NSAttributedString.Key: Any] = [
            .font: attributes[.font] ?? fallback[.font]!,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: attributes[.paragraphStyle] ?? fallback[.paragraphStyle]!,
        ]
        if let background = attributes[.backgroundColor] {
            typing[.backgroundColor] = background
        }
        return typing
    }

    private static func attributes(at location: Int, in storage: NSTextStorage) -> [NSAttributedString.Key: Any]? {
        guard storage.length > 0 else { return nil }
        let clamped = min(max(location, 0), storage.length - 1)
        return storage.attributes(at: clamped, effectiveRange: nil)
    }

    // MARK: range selection

    /// The full line range(s) an edit touched, expanded to the whole
    /// fenced code block when the edit lands inside one. `editedRange`
    /// can include the newline that joined/split two paragraphs, so both
    /// the first and the last character's lines are included.
    private static func restyleRange(for editedRange: NSRange, in text: NSString) -> NSRange {
        let length = text.length
        guard length > 0 else { return NSRange(location: 0, length: 0) }
        let location = min(max(editedRange.location, 0), length)
        let anchor = NSRange(location: min(location, length - 1), length: 0)
        var range = text.lineRange(for: anchor)
        if editedRange.length > 0 {
            let last = min(max(location + editedRange.length - 1, 0), length - 1)
            range = NSUnionRange(range, text.lineRange(for: NSRange(location: last, length: 0)))
        }
        // Also take the line at the end boundary: typing Return splits a
        // paragraph and joining lines restyles both sides of the seam.
        let seam = min(NSMaxRange(range), length - 1)
        range = NSUnionRange(range, text.lineRange(for: NSRange(location: seam, length: 0)))
        if let fence = fencedBlock(containing: range, in: text) {
            range = NSUnionRange(range, fence)
        }
        return NSIntersectionRange(range, NSRange(location: 0, length: length))
    }

    /// The fenced code block (opening fence line through closing fence
    /// line, or the end of the text when unclosed) intersecting `range`.
    private static func fencedBlock(containing range: NSRange, in text: NSString) -> NSRange? {
        // Cheap gate: no fence marker up to the range, no block to find.
        let probeLength = min(NSMaxRange(range) + 3, text.length)
        guard probeLength > 0,
            text.range(of: "```", options: [], range: NSRange(location: 0, length: probeLength))
                .location != NSNotFound
        else { return nil }

        var blockStart: Int?
        var location = 0
        while location < text.length {
            let lineRange = text.lineRange(for: NSRange(location: location, length: 0))
            let line = text.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("```") {
                if let start = blockStart {
                    let block = NSRange(location: start, length: NSMaxRange(lineRange) - start)
                    if NSIntersectionRange(block, range).length > 0 { return block }
                    blockStart = nil
                } else {
                    blockStart = lineRange.location
                }
            }
            location = NSMaxRange(lineRange)
        }
        guard let start = blockStart else { return nil }
        let block = NSRange(location: start, length: text.length - start)
        return NSIntersectionRange(block, range).length > 0 ? block : nil
    }

    // MARK: block pass

    /// Line-oriented block styling: headings, fenced code, quotes,
    /// lists and task checkboxes. The paragraph style is replaced (not
    /// merged) so glyphs never inherit a previous line's indent. The
    /// range starts at a line boundary and (for edits inside code) at a
    /// fence marker, so the fence toggle is correct for a partial pass.
    private static func styleBlocks(in storage: NSTextStorage, range: NSRange) {
        let text = storage.string as NSString
        var inCodeFence = false
        var location = range.location
        while location < NSMaxRange(range) {
            let lineRange = text.lineRange(for: NSRange(location: location, length: 0))
            let line = text.substring(with: lineRange).trimmingCharacters(in: .newlines)
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                applyCodeBlockStyle(lineRange, to: storage)
                inCodeFence.toggle()
            } else if inCodeFence {
                applyCodeBlockStyle(lineRange, to: storage)
            } else {
                applyBlockStyle(line: line, range: lineRange, to: storage)
            }
            location = NSMaxRange(lineRange)
        }
    }

    private static func applyCodeBlockStyle(_ range: NSRange, to storage: NSTextStorage) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.headIndent = 12
        paragraph.firstLineHeadIndent = 12
        paragraph.paragraphSpacing = 0
        storage.addAttributes(
            [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.18),
                .paragraphStyle: paragraph,
            ], range: range)
    }

    private static func applyBlockStyle(line: String, range: NSRange, to storage: NSTextStorage) {
        let level = headingLevel(of: line)
        if level > 0 {
            let size: CGFloat =
                switch level {
                case 1: 20
                case 2: 17
                case 3: 15
                default: 14
                }
            let font = NSFont.systemFont(ofSize: size, weight: level <= 2 ? .bold : .semibold)
            storage.addAttribute(.font, value: font, range: range)
            storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
            dimPrefix("#", count: level, in: range, storage: storage)
            return
        }

        let indentation = leadingSpaceCount(of: line)
        if let marker = listMarker(of: line) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 1.5
            paragraph.paragraphSpacing = 2
            paragraph.headIndent = CGFloat(indentation + 18)
            paragraph.firstLineHeadIndent = CGFloat(indentation)
            storage.addAttribute(.paragraphStyle, value: paragraph, range: range)
            let markerRange = NSRange(location: range.location + indentation, length: marker.count)
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: markerRange)
            if marker.contains("[ ]") || marker.contains("[x]") || marker.contains("[X]") {
                storage.addAttribute(
                    .foregroundColor, value: NSColor.tertiaryLabelColor,
                    range: NSRange(location: range.location + indentation, length: 5))
            }
            return
        }

        if line.trimmingCharacters(in: .whitespaces).hasPrefix(">") {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 1.5
            paragraph.paragraphSpacing = 2
            paragraph.headIndent = 14
            paragraph.firstLineHeadIndent = 0
            storage.addAttributes(
                [
                    .paragraphStyle: paragraph,
                    .foregroundColor: NSColor.secondaryLabelColor,
                ], range: range)
        }
    }

    private static func headingLevel(of line: String) -> Int {
        var count = 0
        for character in line {
            if character == "#", count < 6 {
                count += 1
            } else {
                break
            }
        }
        guard count > 0, line.dropFirst(count).hasPrefix(" ") else { return 0 }
        return count
    }

    private static func leadingSpaceCount(of line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.count
    }

    /// The list prefix ("- ", "* ", "1. ", "- [ ] ") at this line's
    /// indentation, if any.
    private static func listMarker(of line: String) -> String? {
        let indent = leadingSpaceCount(of: line)
        let rest = line.dropFirst(indent)
        for marker in ["- [ ] ", "- [x] ", "- [X] ", "* ", "- ", "+ "] where rest.hasPrefix(marker) {
            return marker
        }
        guard let dot = rest.firstIndex(of: ".") else { return nil }
        let digits = rest[..<dot]
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber),
            rest[rest.index(after: dot)...].hasPrefix(" ")
        else { return nil }
        return String(rest[..<rest.index(after: dot)]) + " "
    }

    private static func dimPrefix(_ token: String, count: Int, in range: NSRange, storage: NSTextStorage) {
        let length = token.count * count
        guard length <= range.length else { return }
        storage.addAttribute(
            .foregroundColor, value: NSColor.tertiaryLabelColor,
            range: NSRange(location: range.location, length: length))
    }

    // MARK: inline pass

    private static func styleInline(in storage: NSTextStorage, range: NSRange) {
        let text = storage.string as NSString
        applyLinks(text: text, range: range, storage: storage)
        applyCodeSpans(text: text, range: range, storage: storage)
        applyEmphasis(text: text, range: range, regex: boldRegex, storage: storage, trait: .bold)
        applyEmphasis(text: text, range: range, regex: italicStarRegex, storage: storage, trait: .italic)
        applyEmphasis(
            text: text, range: range, regex: italicUnderscoreRegex, storage: storage, trait: .italic)
        applyStrikethrough(text: text, range: range, storage: storage)
    }

    private static func applyLinks(text: NSString, range: NSRange, storage: NSTextStorage) {
        for match in linkRegex.matches(in: text as String, range: range) {
            guard match.numberOfRanges == 3 else { continue }
            let rawURL = text.substring(with: match.range(at: 2))
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range)
            guard let url = URL(string: rawURL) else { continue }
            storage.addAttributes(
                [
                    .link: url,
                    .foregroundColor: NSColor.linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                ], range: match.range(at: 1))
        }
    }

    private static func applyCodeSpans(text: NSString, range: NSRange, storage: NSTextStorage) {
        for match in codeSpanRegex.matches(in: text as String, range: range) {
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range)
            storage.addAttributes(
                [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                    .foregroundColor: NSColor.labelColor,
                    .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.22),
                ], range: match.range(at: 1))
        }
    }

    private static func applyEmphasis(
        text: NSString, range: NSRange, regex: NSRegularExpression, storage: NSTextStorage,
        trait: NSFontDescriptor.SymbolicTraits
    ) {
        for match in regex.matches(in: text as String, range: range) {
            let content = match.range(at: 1)
            guard let current = storage.attribute(.font, at: content.location, effectiveRange: nil) as? NSFont
            else { continue }
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range)
            storage.addAttributes(
                [
                    .font: font(current, adding: trait),
                    .foregroundColor: NSColor.labelColor,
                ], range: content)
        }
    }

    private static func applyStrikethrough(text: NSString, range: NSRange, storage: NSTextStorage) {
        for match in strikethroughRegex.matches(in: text as String, range: range) {
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range)
            storage.addAttributes(
                [
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .foregroundColor: NSColor.secondaryLabelColor,
                ], range: match.range(at: 1))
        }
    }

    /// The same font with one symbolic trait added, preserving family,
    /// size and weight.
    private static func font(_ font: NSFont, adding trait: NSFontDescriptor.SymbolicTraits) -> NSFont {
        let traits = font.fontDescriptor.symbolicTraits.union(trait)
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: 0) ?? font
    }
}
