import AppKit
import MapLibrary

/// One "Linked From" row (F-REL-5): the map and node whose `x-arbor`
/// link points at the selected node. Pure mapping from the index's
/// `Backlink`, so the popover's text is testable without a window.
struct LinkedFromEntry: Equatable {
    let docID: String
    let nodeID: String
    let documentTitle: String
    let nodeTitle: String
    let path: String

    init(backlink: Backlink) {
        docID = backlink.sourceDocID
        nodeID = backlink.sourceNodeID
        documentTitle = backlink.sourceDocumentTitle
        nodeTitle = backlink.sourceNodeTitle
        path = backlink.sourcePath
    }

    /// The node's title, or the document's when the source node has no
    /// text (the row must still name something).
    var displayTitle: String {
        nodeTitle.isEmpty ? documentTitle : nodeTitle
    }

    /// The VoiceOver/tooltip sentence for the row.
    var accessibilityDescription: String {
        nodeTitle.isEmpty
            ? "In \(documentTitle)"
            : "\(nodeTitle), in \(documentTitle)"
    }
}

/// F-REL-5's "Linked From" surface: a small non-modal popover listing
/// the selected node's backlinks from the library index. One click
/// follows a row through `ExternalLinkRouter`. The panel is view-only —
/// it never mutates a map.
@MainActor
final class BacklinksPanelController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let content = BacklinksContentController()

    var onOpen: ((LinkedFromEntry) -> Void)? {
        get { content.onOpen }
        set { content.onOpen = newValue }
    }

    override init() {
        super.init()
        popover.behavior = .transient
        // No close animation: `presentLoading` closes and re-shows when a
        // second invocation arrives; an animated close would swallow the
        // immediate re-show.
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = content
        popover.contentSize = NSSize(width: 340, height: 96)
    }

    /// Shows the panel immediately, with the index query still running.
    func presentLoading(anchor: NSRect, of view: NSView) {
        content.show(state: .loading)
        if popover.isShown {
            popover.performClose(nil)
        }
        popover.show(relativeTo: anchor, of: view, preferredEdge: .maxY)
    }

    /// Lands the query's result; the popover resizes to fit.
    func show(entries: [LinkedFromEntry]) {
        content.show(state: entries.isEmpty ? .empty : .entries(entries))
        popover.contentSize = NSSize(width: 340, height: 60 + CGFloat(entries.count) * 26)
    }

    func close() {
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        content.show(state: .loading)
    }
}

/// The popover's content: a header, a status line and one button per
/// backlink. Programmatic AppKit so it stays out of the SwiftUI
/// inspector (a hosted popover, like the other M3 panels).
@MainActor
final class BacklinksContentController: NSViewController {
    enum State {
        case loading
        case empty
        case entries([LinkedFromEntry])
    }

    var onOpen: ((LinkedFromEntry) -> Void)?
    private let header = NSTextField(labelWithString: "Linked From")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let rowsStack = NSStackView()
    private var entries: [LinkedFromEntry] = []

    override func loadView() {
        header.font = .systemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .semibold)
        header.setAccessibilityLabel("Linked From")
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 2

        let stack = NSStackView(views: [header, status, rowsStack])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 96))
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
        ])
        view = root
    }

    func show(state: State) {
        _ = view
        for row in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        entries = []
        switch state {
        case .loading:
            status.stringValue = "Searching the library index…"
        case .empty:
            status.stringValue = "No other map links to this node."
        case .entries(let found):
            entries = found
            status.stringValue =
                found.count == 1
                ? "1 map links to this node"
                : "\(found.count) maps link to this node"
            for (index, entry) in found.enumerated() {
                rowsStack.addArrangedSubview(row(for: entry, at: index))
            }
        }
    }

    private func row(for entry: LinkedFromEntry, at index: Int) -> NSButton {
        let button = NSButton(
            title: entry.displayTitle, target: self, action: #selector(openRow(_:)))
        button.tag = index
        button.bezelStyle = .inline
        button.isBordered = false
        button.alignment = .left
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.toolTip = entry.path
        button.setAccessibilityLabel(entry.accessibilityDescription)
        button.setAccessibilityHelp("Opens the linked node in its map")
        return button
    }

    @objc private func openRow(_ sender: NSButton) {
        guard entries.indices.contains(sender.tag) else { return }
        onOpen?(entries[sender.tag])
    }
}
