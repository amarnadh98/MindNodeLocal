import AppKit
import CanvasKit
import MapCore
import MapRender

/// One variable-height outline row (F-OUT-2/5): a wrapping, run-styled
/// title, an optional two-line note preview, an image thumbnail, tag
/// pills, the shared task mark and due chip, plus the trailing
/// note/link/tag indicators F-OUT-2 asks for. Manual layout through
/// `OutlineRowMetrics` keeps reuse cheap and the height exact.
@MainActor
final class OutlineRowCellView: NSTableCellView {
    static let cellIdentifier = NSUserInterfaceItemIdentifier("outline.row.cell")

    private let taskButton = OutlineTaskButton()
    private let dueChip = OutlineDueChip()
    private let titleField = NSTextField(labelWithString: "")
    private let noteField = NSTextField(labelWithString: "")
    private let tagPills = OutlineTagPillsView()
    private let thumbnailView = NSImageView()
    private let indicatorStack = NSStackView(views: [])
    private let noteIcon = OutlineRowCellView.symbolView("note.text")
    private let linkIcon = OutlineRowCellView.symbolView("link")
    private let tagsIcon = OutlineRowCellView.symbolView("tag")

    private var content: OutlineRowContent?
    private weak var controller: OutlineViewController?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width]

        titleField.font = NSFont.systemFont(ofSize: OutlineRowMetrics.titleFont.size)
        titleField.lineBreakMode = .byWordWrapping
        titleField.maximumNumberOfLines = 0
        titleField.usesSingleLineMode = false
        titleField.cell?.wraps = true
        titleField.cell?.isScrollable = false
        titleField.identifier = NSUserInterfaceItemIdentifier("title")
        titleField.setAccessibilityLabel("Title")
        textField = titleField

        noteField.font = NSFont.systemFont(ofSize: OutlineRowMetrics.noteFont.size)
        noteField.textColor = .secondaryLabelColor
        noteField.lineBreakMode = .byWordWrapping
        noteField.maximumNumberOfLines = 2
        noteField.usesSingleLineMode = false
        noteField.cell?.wraps = true
        noteField.cell?.isScrollable = false
        noteField.setAccessibilityLabel("Note")

        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 4
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        thumbnailView.setAccessibilityLabel("Image")

        tagPills.setAccessibilityLabel("Tags")

        indicatorStack.orientation = .horizontal
        indicatorStack.spacing = OutlineRowMetrics.indicatorGap
        indicatorStack.alignment = .centerY
        indicatorStack.translatesAutoresizingMaskIntoConstraints = true
        for icon in [noteIcon, linkIcon, tagsIcon] {
            indicatorStack.addArrangedSubview(icon)
        }

        for view in [taskButton, dueChip, titleField, noteField, tagPills, thumbnailView, indicatorStack] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    /// Configures for `content`; `layout()` then places the pieces.
    func configure(content: OutlineRowContent, controller: OutlineViewController) {
        self.content = content
        self.controller = controller
        let node = content.node
        titleField.attributedStringValue = NodeTitleText.attributed(
            node.title,
            baseFont: NSFont.systemFont(ofSize: OutlineRowMetrics.titleFont.size),
            baseColor: .labelColor)

        taskButton.rowID = node.id
        taskButton.controller = controller
        taskButton.mark = content.decorations?.task
        taskButton.isHidden = content.decorations?.task == nil

        dueChip.badge = content.due
        dueChip.isHidden = content.due == nil

        if let preview = content.notePreview {
            noteField.stringValue = preview
            noteField.isHidden = false
        } else {
            noteField.stringValue = ""
            noteField.isHidden = true
        }

        tagPills.pills = content.options.showsTags ? content.tags : []
        tagPills.isHidden = tagPills.pills.isEmpty

        if let thumbnail = content.thumbnail {
            thumbnailView.image = NSImage(
                cgImage: thumbnail,
                size: NSSize(
                    width: OutlineRowMetrics.thumbnailSize, height: OutlineRowMetrics.thumbnailSize))
            thumbnailView.isHidden = false
        } else {
            thumbnailView.image = nil
            thumbnailView.isHidden = true
        }

        noteIcon.isHidden = !(content.decorations?.hasNote ?? false) || content.options.showsNotes
        linkIcon.isHidden = content.decorations?.linkURL == nil
        tagsIcon.isHidden = content.tags.isEmpty || content.options.showsTags

        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let content else { return }
        let width = bounds.width
        let frames = OutlineRowMetrics.layout(
            node: content.node, decorations: content.decorations, options: content.options,
            width: width)
        taskButton.frame = frames.taskRect ?? .zero
        dueChip.frame = frames.dueRect ?? .zero
        titleField.frame = frames.titleRect
        noteField.frame = frames.noteRect ?? .zero
        tagPills.frame = frames.tagsRect ?? .zero
        thumbnailView.frame = frames.thumbnailRect ?? .zero
        indicatorStack.frame = frames.indicatorsRect ?? .zero
    }

    private static func symbolView(_ symbol: String) -> NSImageView {
        let view = NSImageView()
        let configuration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
        view.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: symbol.replacingOccurrences(of: ".", with: " ")
        )?.withSymbolConfiguration(configuration)
        view.contentTintColor = .tertiaryLabelColor
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame.size.width = OutlineRowMetrics.indicatorWidth
        return view
    }
}

/// The shared task mark (F-TSK-1/2): a checkbox for a leaf task, a
/// progress ring for a branch. Clicking a checkbox flips the task
/// through the document's store (one `setTaskDone` undo step).
@MainActor
final class OutlineTaskButton: NSButton {
    var mark: TaskMark? {
        didSet {
            isHidden = mark == nil
            if case .checkbox = mark {
                isEnabled = true
            } else {
                isEnabled = false
            }
            setAccessibilityValue(accessibilityValueString)
            needsDisplay = true
        }
    }
    var rowID: String?
    weak var controller: OutlineViewController?

    init() {
        super.init(frame: .zero)
        isBordered = false
        isTransparent = true
        title = ""
        target = self
        action = #selector(toggle)
        focusRingType = .none
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel("Task")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    private var accessibilityValueString: String {
        switch mark {
        case .checkbox(done: true): "Completed"
        case .checkbox(done: false): "Not completed"
        case .progress(let completed, let total): "\(completed) of \(total) tasks completed"
        case nil: ""
        }
    }

    @objc private func toggle() {
        guard case .checkbox = mark, let rowID else { return }
        controller?.toggleTask(rowID: rowID)
    }

    override func draw(_ dirtyRect: NSRect) {
        switch mark {
        case .checkbox(let done):
            drawCheckbox(done: done)
        case .progress(let completed, let total):
            drawProgressRing(completed: completed, total: total)
        case nil:
            break
        }
    }

    private func drawCheckbox(done: Bool) {
        let box = bounds.insetBy(dx: 1.25, dy: 1.25)
        let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
        path.lineWidth = 1.5
        NSColor.secondaryLabelColor.setStroke()
        path.stroke()
        guard done else { return }
        let check = NSBezierPath()
        check.move(to: NSPoint(x: bounds.minX + bounds.width * 0.22, y: bounds.midY + 1))
        check.line(to: NSPoint(x: bounds.minX + bounds.width * 0.44, y: bounds.maxY - 3))
        check.line(to: NSPoint(x: bounds.maxX - 2, y: bounds.minY + 3))
        check.lineWidth = 1.8
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        NSColor.labelColor.setStroke()
        check.stroke()
    }

    private func drawProgressRing(completed: Int, total: Int) {
        guard total > 0 else { return }
        let inset = bounds.insetBy(dx: 1.75, dy: 1.75)
        let ring = NSBezierPath(ovalIn: inset)
        ring.lineWidth = 1.75
        NSColor.secondaryLabelColor.setStroke()
        ring.stroke()
        guard completed > 0 else { return }
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) / 2 - 2.5
        let wedge = NSBezierPath()
        wedge.move(to: center)
        wedge.appendArc(
            withCenter: center, radius: radius, startAngle: -90,
            endAngle: -90 + CGFloat(completed) / CGFloat(total) * 360, clockwise: false)
        wedge.close()
        NSColor.labelColor.setFill()
        wedge.fill()
    }
}

/// The due-date chip (F-TSK-3): the same label the canvas draws, red
/// when overdue. Pure drawing; the label/width come from the shared
/// decoration value.
@MainActor
final class OutlineDueChip: NSView {
    var badge: DueDateBadge? {
        didSet {
            isHidden = badge == nil
            setAccessibilityValue(badge?.text ?? "")
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityLabel("Due date")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let badge else { return }
        let color = badge.isOverdue ? NSColor.systemRed : NSColor.secondaryLabelColor
        let background =
            badge.isOverdue
            ? NSColor.systemRed.withAlphaComponent(0.16)
            : NSColor.quaternaryLabelColor.withAlphaComponent(0.55)
        let rect = bounds.insetBy(dx: 0, dy: 0.5)
        background.setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NodeDecorationMetrics.dueChipFontSize, weight: .medium),
            .foregroundColor: color,
        ]
        let size = (badge.text as NSString).size(withAttributes: attributes)
        let origin = NSPoint(
            x: max(2, (rect.width - size.width) / 2), y: (rect.height - size.height) / 2)
        (badge.text as NSString).draw(at: origin, withAttributes: attributes)
    }
}

/// The tag pills under a title (F-TAG-1): the tag's color with a
/// contrast-appropriate label, stopping at the row's right edge.
@MainActor
final class OutlineTagPillsView: NSView {
    var pills: [TagPill] = [] {
        didSet {
            isHidden = pills.isEmpty
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let font = NSFont.systemFont(ofSize: 9, weight: .medium)
        var cursor: CGFloat = 0
        for pill in pills {
            let color =
                ThemeHex.color(pill.colorHex).flatMap(NSColor.init(cgColor:))
                ?? NSColor.secondaryLabelColor
            let labelColor: NSColor =
                OutlineTagPillsView.luminance(pill.colorHex) > 0.55
                ? NSColor(calibratedWhite: 0.1, alpha: 1)
                : NSColor.white
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: labelColor,
            ]
            let textWidth = (pill.name as NSString).size(withAttributes: attributes).width
            let width = min(textWidth + 10, bounds.width - cursor)
            guard width > 6 else { break }
            let rect = NSRect(x: cursor, y: 1, width: width, height: bounds.height - 2)
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            let textHeight = (pill.name as NSString).size(withAttributes: attributes).height
            (pill.name as NSString).draw(
                in: rect.insetBy(dx: 5, dy: (rect.height - textHeight) / 2),
                withAttributes: attributes)
            cursor += width + NodeDecorationMetrics.pillGap
            guard cursor < bounds.width else { break }
        }
    }

    /// WCAG-style relative luminance of a `#RRGGBB` color (the same
    /// rule the renderer uses to pick a pill's label color).
    static func luminance(_ hex: String) -> Double {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return 0.5 }
        func channel(_ raw: UInt32) -> Double {
            let component = Double(raw) / 255
            return component <= 0.03928
                ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((value >> 16) & 0xFF)
            + 0.7152 * channel((value >> 8) & 0xFF)
            + 0.0722 * channel(value & 0xFF)
    }
}
