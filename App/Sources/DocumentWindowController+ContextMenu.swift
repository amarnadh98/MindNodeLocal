import AppKit
import CanvasKit
import MapCore

/// The canvas's right-click menus (SPEC §6.2). Every entry is a copy of a
/// menu-bar item, found by its action, so names, validation and behaviour
/// cannot drift apart from the menu bar.
@MainActor
extension DocumentWindowController {
    func installContextMenu() {
        canvas.onContextMenu = { [weak self] target, point in self?.contextMenu(for: target, at: point) }
    }

    func contextMenu(for target: CanvasMenuTarget, at point: CGPoint) -> NSMenu {
        let builder = ContextMenuBuilder(source: NSApp.mainMenu, controller: self)
        switch target {
        case .node: buildNodeMenu(builder)
        case .drawing: buildDrawingMenu(builder)
        case .connection:
            builder.add(titled: "Edit Label", #selector(editConnectionLabelAction(_:)))
            builder.divide()
            builder.add(#selector(CanvasView.jumpToConnectionStartAction(_:)))
            builder.add(#selector(CanvasView.jumpToConnectionEndAction(_:)))
            builder.divide()
            builder.add(#selector(deleteSubtreeAction(_:)))
        case .boundary:
            builder.add(#selector(deleteSubtreeAction(_:)))
        case .canvas: buildCanvasMenu(builder, at: point)
        }
        return builder.menu
    }

    private func buildNodeMenu(_ builder: ContextMenuBuilder) {
        builder.add(#selector(editTitleAction(_:)))
        builder.add(#selector(addChildAction(_:)))
        builder.add(#selector(addSiblingBelowAction(_:)))
        builder.add(#selector(insertParentAction(_:)))
        builder.divide()
        builder.add(#selector(toggleTaskAction(_:)))
        builder.addIfUsable(#selector(completeTaskAction(_:)))
        builder.add(#selector(noteAction(_:)))
        builder.add(#selector(linkAction(_:)))
        builder.addIfUsable(#selector(openLinkAction(_:)))
        builder.add(#selector(tagsAction(_:)))
        builder.add(#selector(imageAction(_:)))
        builder.divide()
        builder.add(#selector(addConnectionAction(_:)))
        builder.add(#selector(addBoundaryAction(_:)))
        builder.addIfUsable(#selector(addSummaryAction(_:)))
        builder.divide()
        builder.add(#selector(toggleNodeShapeAction(_:)))
        builder.addSubmenu(of: #selector(applyShapeAction(_:)))
        builder.add(#selector(copyStyleAction(_:)))
        builder.addIfUsable(#selector(pasteStyleAction(_:)))
        builder.addIfUsable(#selector(resetStyleAction(_:)))
        builder.divide()
        builder.addIfUsable(#selector(toggleFoldAction(_:)))
        builder.addSubmenu(of: #selector(sortChildrenAction(_:)))
        builder.addSubmenu(of: #selector(pinSideAction(_:)))
        builder.addIfUsable(#selector(resetPositionAction(_:)))
        builder.add(#selector(focusModeAction(_:)))
        builder.addIfUsable(#selector(studyBranchAction(_:)))
        addClipboard(builder)
    }

    private func buildDrawingMenu(_ builder: ContextMenuBuilder) {
        builder.addIfUsable(#selector(editDrawingTextAction(_:)))
        builder.addSubmenu(of: #selector(changeDrawingShapeAction(_:)))
        builder.addSubmenu(of: #selector(rotateDrawingsAction(_:)))
        builder.divide()
        builder.add(#selector(copyStyleAction(_:)))
        builder.addIfUsable(#selector(pasteStyleAction(_:)))
        builder.divide()
        builder.addSubmenu(of: #selector(arrangeDrawingAction(_:)))
        builder.addSubmenu(of: #selector(alignDrawingsAction(_:)))
        builder.addIfUsable(#selector(groupDrawingsAction(_:)))
        builder.addIfUsable(#selector(ungroupDrawingsAction(_:)))
        builder.add(#selector(lockDrawingsAction(_:)))
        builder.add(#selector(saveShapeAction(_:)))
        addClipboard(builder)
    }

    private func buildCanvasMenu(_ builder: ContextMenuBuilder, at point: CGPoint) {
        // These two happen where the click was, not where the pointer is
        // once the menu closes.
        builder.add(titled: "New Root Here", #selector(newRootHereAction(_:)), at: point)
        builder.add(titled: "Paste", #selector(pasteHereAction(_:)), at: point)
        builder.divide()
        builder.add(#selector(insertPictureAction(_:)))
        builder.addSubmenu(of: #selector(insertStarterAction(_:)))
        builder.addIfUsable(#selector(unlockDrawingsAction(_:)))
        builder.divide()
        builder.add(#selector(selectAllAction(_:)))
        builder.add(#selector(CanvasView.zoomToFitAction(_:)))
        builder.add(#selector(CanvasView.actualSizeAction(_:)))
        builder.divide()
        builder.add(#selector(toggleDrawingToolsAction(_:)))
        builder.add(#selector(toggleMinimapAction(_:)))
    }

    private func addClipboard(_ builder: ContextMenuBuilder) {
        builder.divide()
        builder.add(#selector(NSText.cut(_:)))
        builder.add(#selector(NSText.copy(_:)))
        builder.add(#selector(NSText.paste(_:)))
        builder.add(#selector(duplicateAction(_:)))
        builder.divide()
        builder.add(#selector(deleteSubtreeAction(_:)))
    }

    // MARK: actions only these menus have

    @objc func editConnectionLabelAction(_ sender: Any?) { canvas.beginConnectionLabelEditing() }

    @objc func newRootHereAction(_ sender: NSMenuItem) {
        guard let point = (sender.representedObject as? NSValue)?.pointValue else { return }
        createFloatingNode(at: point)
    }

    @objc func pasteHereAction(_ sender: NSMenuItem) {
        pastePoint = (sender.representedObject as? NSValue)?.pointValue
        defer { pastePoint = nil }
        paste(sender)
    }

    // MARK: copy and paste style (SPEC §6.1: ⌥⌘C / ⌥⌘V)

    @objc func copyStyleAction(_ sender: Any?) {
        if let drawing = board.selected.first {
            StyleClipboard.shared.content = .drawing(drawing)
        } else if let id = canvas.selection.min(), let node = store?.model.nodes[id] {
            StyleClipboard.shared.content = .node(node.style ?? NodeStylePatch())
        }
    }

    @objc func pasteStyleAction(_ sender: Any?) {
        switch StyleClipboard.shared.content {
        case .drawing(let source): board.adoptLook(of: source)
        case .node(let patch):
            // The whole look: what the source leaves to the theme is
            // left to the theme here as well.
            performStyleCommandOnSelection { ids in
                .group(
                    name: "Paste Style",
                    commands: [.resetStyle(ids: ids, keys: nil), .setStyle(ids: ids, patch: patch)])
            }
        case nil: break
        }
    }

    func validateStyleClipboardMenuItem(_ item: NSMenuItem) -> Bool? {
        let hasNodes = !canvas.isEditing && !canvas.selection.isEmpty
        switch item.action {
        case #selector(copyStyleAction(_:)):
            return hasNodes || !board.selection.isEmpty
        case #selector(pasteStyleAction(_:)):
            guard store?.isReadOnly == false else { return false }
            return switch StyleClipboard.shared.content {
            case .drawing: !board.selection.isEmpty
            case .node: hasNodes
            case nil: false
            }
        case #selector(newRootHereAction(_:)), #selector(pasteHereAction(_:)),
            #selector(editConnectionLabelAction(_:)):
            return store?.isReadOnly == false
        default: return nil
        }
    }
}

/// The last copied look, shared by every window and gone at quit; the
/// real clipboard keeps its contents.
@MainActor
final class StyleClipboard {
    enum Content {
        case node(NodeStylePatch)
        case drawing(DrawElement)
    }

    static let shared = StyleClipboard()
    var content: Content?
}

/// Copies items out of the menu bar into a context menu.
@MainActor
final class ContextMenuBuilder {
    let menu = NSMenu()
    private let source: NSMenu?
    private weak var controller: DocumentWindowController?
    private var needsDivider = false

    init(source: NSMenu?, controller: DocumentWindowController) {
        self.source = source
        self.controller = controller
    }

    func divide() { needsDivider = menu.numberOfItems > 0 }

    func add(_ action: Selector) {
        if let original = find(action, in: source) { append(original) }
    }

    /// Leaves out what would only be a gray line.
    func addIfUsable(_ action: Selector) {
        if let original = find(action, in: source), isUsable(original) { append(original) }
    }

    /// The submenu holding `action`, unless all of it is unavailable.
    func addSubmenu(of action: Selector) {
        guard let submenu = find(action, in: source)?.menu, submenu.items.contains(where: isUsable),
            let parent = submenu.supermenu?.items.first(where: { $0.submenu === submenu })
        else { return }
        append(parent)
    }

    func add(titled title: String, _ action: Selector, at point: CGPoint? = nil) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.representedObject = point.map { NSValue(point: $0) }
        insert(item)
    }

    private func append(_ original: NSMenuItem) {
        guard let copy = original.copy() as? NSMenuItem else { return }
        strip(copy)
        insert(copy)
    }

    private func insert(_ item: NSMenuItem) {
        if needsDivider { menu.addItem(.separator()) }
        needsDivider = false
        menu.addItem(item)
    }

    /// Context menus show no shortcuts, and a second item holding one
    /// could answer it.
    private func strip(_ item: NSMenuItem) {
        item.keyEquivalent = ""
        item.badge = nil
        item.submenu?.items.forEach(strip)
    }

    private func isUsable(_ item: NSMenuItem) -> Bool { controller?.validateMenuItem(item) ?? false }

    private func find(_ action: Selector, in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.action == action, !item.isHidden { return item }
            if let found = find(action, in: item.submenu) { return found }
        }
        return nil
    }
}
