import AppKit
import CanvasKit
import MapCore
import MapIO

/// The `NSOutlineView` datasource + delegate (F-OUT-2/4/6). Items are
/// node ids (`String`); roots are the model's root list in creation
/// order, and a root's children follow the map's clockwise visual
/// order (`OutlineModel.displayedChildren`, sides resolved from the
/// live scene). Every mutation routes through the controller, which
/// performs one `MapCommand` through the document's `MapStore`.
///
/// The drag & drop half (F-OUT-4, SPEC §6.2) lives in
/// `OutlineDataSource+Drops.swift` to keep this body under the lint
/// budget.
@MainActor
final class OutlineDataSource: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    static let rowType = NSPasteboard.PasteboardType("com.arbor.outline.row")

    weak var controller: OutlineViewController?

    /// Read by the drop extension (a separate file): the projection's
    /// source of truth is the live store.
    var model: MapModel? { controller?.model }

    // MARK: tree structure

    func outlineView(
        _ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?
    ) -> Int {
        guard let controller else { return 0 }
        guard let parentID = item as? String else { return controller.rootIDs().count }
        guard let parent = model?.nodes[parentID] else { return 0 }
        // Folded children are simply absent from the outline: the
        // datasource only ever reports them for an expanded (unfolded)
        // row, mirroring `node.folded` as the single truth. The F-OUT-5
        // open-tasks filter narrows that same displayed list.
        return parent.folded ? 0 : controller.displayedChildren(of: parentID).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let controller else { return "" }
        guard let parentID = item as? String else { return controller.rootIDs()[index] }
        return controller.displayedChildren(of: parentID)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let controller, let id = item as? String else { return false }
        return controller.hasDisplayedChildren(id)
    }

    // MARK: row views (F-OUT-2)

    func outlineView(
        _ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any
    ) -> NSView? {
        guard let controller, let id = item as? String,
            let content = controller.content(for: id)
        else { return nil }
        let cell =
            (outlineView.makeView(withIdentifier: OutlineRowCellView.cellIdentifier, owner: self)
                as? OutlineRowCellView)
            ?? OutlineRowCellView(frame: .zero)
        cell.identifier = OutlineRowCellView.cellIdentifier
        cell.configure(content: content, controller: controller)
        return cell
    }

    /// Variable heights (F-OUT-5): the controller's memo answers; it
    /// only re-measures a row whose content or width changed.
    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let controller, let id = item as? String else {
            return OutlineViewController.rowHeight
        }
        return controller.height(ofRow: id)
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        guard let controller, let id = item as? String, model?.nodes[id] != nil else { return nil }
        let rowView = OutlineRowView(frame: .zero)
        rowView.depth = controller.depth(of: id)
        return rowView
    }

    // MARK: forwarded view notifications

    func outlineViewItemDidExpand(_ notification: Notification) {
        if let id = notification.userInfo?["NSObject"] as? String {
            controller?.outlineViewItemDidChange(expanded: true, id: id)
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if let id = notification.userInfo?["NSObject"] as? String {
            controller?.outlineViewItemDidChange(expanded: false, id: id)
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        controller?.outlineViewSelectionDidChange()
    }
}
