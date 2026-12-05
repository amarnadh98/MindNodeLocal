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
/// touches the selection.
enum MarkdownNoteStyler {
    static let baseFontSize: CGFloat = 13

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

    /// Applies the full Markdown style over `storage`.
    static func apply(to storage: NSTextStorage) {
        guard storage.length > 0 else { return }
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(baseAttributes(), range: full)
        styleBlocks(in: storage)
        styleInline(in: storage)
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

    // MARK: block pass

    /// Line-oriented block styling: headings, fenced code, quotes,
    /// lists and task checkboxes. The paragraph style is replaced (not
    /// merged) so glyphs never inherit a previous line's indent.
    private static func styleBlocks(in storage: NSTextStorage) {
        let text = storage.string as NSString
        var inCodeFence = false
        var location = 0
        while location < text.length {
            let lineRange = text.lineRange(for: NSRange(location: location, length: 0))
            let rawLine = text.substring(with: lineRange)
            let line = rawLine.trimmingCharacters(in: .newlines)
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                let codeRange = lineRange
                applyCodeBlockStyle(codeRange, to: storage)
                inCodeFence.toggle()
                location = NSMaxRange(lineRange)
                continue
            }
            if inCodeFence {
                applyCodeBlockStyle(lineRange, to: storage)
                location = NSMaxRange(lineRange)
                continue
            }

            applyBlockStyle(line: line, range: lineRange, to: storage)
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

    private static func styleInline(in storage: NSTextStorage) {
        let text = storage.string as NSString
        let full = NSRange(location: 0, length: text.length)
        applyLinks(text: text, range: full, storage: storage)
        applyCodeSpans(text: text, range: full, storage: storage)
        applyEmphasis(text: text, range: full, pattern: #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#, storage: storage, trait: .bold)
        applyEmphasis(
            text: text, range: full, pattern: #"(?<!\*)\*(?!\*)(?=\S)(.+?)(?<=\S)\*(?!\*)"#, storage: storage,
            trait: .italic)
        applyEmphasis(
            text: text, range: full, pattern: #"(?<!_)_(?!_)(?=\S)(.+?)(?<=\S)_(?!_)"#, storage: storage, trait: .italic
        )
        applyStrikethrough(text: text, range: full, storage: storage)
    }

    private static func applyLinks(text: NSString, range: NSRange, storage: NSTextStorage) {
        let pattern = #"\[([^\]\n]*)\]\(([^)\n]+)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        for match in regex.matches(in: text as String, range: range) {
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
        let pattern = #"(?<!`)`([^`\n]+)`(?!`)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        for match in regex.matches(in: text as String, range: range) {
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
        text: NSString, range: NSRange, pattern: String, storage: NSTextStorage,
        trait: NSFontDescriptor.SymbolicTraits
    ) {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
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
        let pattern = #"~~(?=\S)(.+?)(?<=\S)~~"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        for match in regex.matches(in: text as String, range: range) {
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
