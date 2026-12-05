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

    /// Whether the row draws its image thumbnail — the media test checks
    /// that an async decode reaches this reused cell.
    var isThumbnailVisible: Bool { !thumbnailView.isHidden }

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
