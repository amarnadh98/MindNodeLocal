import AppKit
import CanvasKit
import Combine
import MapCore
import MapRender
import SwiftUI

/// The document's trailing split panes (SPEC §4.1, F-STY-2/3/4/6/7/8,
/// F-LAY-12, F-CNT-1): the inspector and the persistent Notes sidebar
/// share ONE `NSSplitViewController`, hidden by default with each
/// visibility persisted in `DocumentPreferences`. The panes own no
/// model state — every mutation routes through the host document's
/// `MapStore` as one `MapCommand` (one undo step), and hover previews
/// are view-only.
///
/// Window integration: the split installs lazily — a window without a
/// pane keeps `window.contentView` exactly as the view modes built it
/// (map, outline, side-by-side); toggling wraps the CURRENT main view
/// as the split's main item, so ⌘1/⌘2/⌘3 keep working through the
/// host's `setMainContentView` and the canvas instance never rebuilds.
/// Either pane may be toggled independently while the other stays.
@MainActor
final class InspectorPaneController {
    let model = InspectorModel()
    private var hosting: NSHostingController<InspectorView>?
    private(set) var inspectorItem: NSSplitViewItem?
    private(set) var notesItem: NSSplitViewItem?
    private(set) var slidesItem: NSSplitViewItem?
    private(set) var splitController: NSSplitViewController?
    private(set) var mainController: NSViewController?

    /// The window hosting these panes; weak — the window controller
    /// owns the pane, never the other way around.
    weak var host: DocumentWindowController?

    /// The split exists whenever any pane is installed.
    var hasSplit: Bool { splitController != nil }
    var isInstalled: Bool { inspectorItem != nil }
    var isVisible: Bool { inspectorItem?.isCollapsed == false }
    var hasNotesPane: Bool { notesItem != nil }
    var isNotesPaneVisible: Bool { notesItem?.isCollapsed == false }

    // MARK: inspector (SPEC §4.1: right, hidden by default)

    /// ⌥⌘I: shows/hides the inspector, persisting the choice. Showing
    /// always expands the item (the toggle's own semantics — the stored
    /// preference only decides the window-open state).
    @objc func toggleVisibility() {
        guard let host, let window = host.window else { return }
        if isInstalled {
            removeInspectorPane()
        } else {
            install(in: window, collapsed: false)
        }
        DocumentPreferences.inspectorVisible = isVisible
        host.documentToolbar?.validateVisibleItems()
    }

    /// The first-show path for windows opened with the persisted
    /// preference on (`showWindow` calls this).
    func installIfNeeded() {
        guard !isInstalled, DocumentPreferences.inspectorVisible,
            let window = host?.window
        else { return }
        install(in: window, collapsed: false)
    }

    /// Format ▸ Theme ▸ Show Theme Inspector: a show-always door —
    /// unlike the ⌥⌘I toggle it never uninstalls a visible pane, it
    /// just lands on `tab` (installing when hidden).
    func show(tab: InspectorModel.Tab) {
        guard let host, let window = host.window else { return }
        model.tab = tab
        if !isInstalled {
            install(in: window, collapsed: false)
        }
        DocumentPreferences.inspectorVisible = isVisible
        host.documentToolbar?.validateVisibleItems()
    }

    // MARK: notes sidebar (F-CNT-1)

    // Install/remove live in the extension at the end of this file so
    // the controller's class body stays reviewable.

    private func removeInspectorPane() {
        guard let split = splitController, let item = inspectorItem else { return }
        split.removeSplitViewItem(item)
        inspectorItem = nil
        hosting = nil
        teardownIfEmpty()
    }

    // MARK: split lifecycle

    /// AppKit fits a window to whatever content it is given; the panes
    /// come and go inside the size the user chose.
    private func keepingSize(of window: NSWindow, _ change: () -> Void) {
        let frame = window.frame
        change()
        window.layoutIfNeeded()
        if window.frame != frame { window.setFrame(frame, display: true) }
    }

    private func ensureSplit(in window: NSWindow) {
        guard splitController == nil else { return }
        // One container for good, whatever is in it: replacing the view of
        // a live split item sends side by side into an endless layout.
        let main = NSViewController()
        main.view = NSView(frame: window.contentView?.frame ?? .zero)
        let shown = window.contentView
        let mainItem = NSSplitViewItem(viewController: main)
        mainItem.canCollapse = false
        // The map gives way; the panes keep their widths.
        mainItem.holdingPriority = .init(200)
        mainController = main

        let split = NSSplitViewController()
        split.addSplitViewItem(mainItem)
        splitController = split
        window.contentViewController = split
        if let shown { setMainView(shown) }
    }

    private func install(in window: NSWindow, collapsed: Bool) {
        guard inspectorItem == nil else { return }
        keepingSize(of: window) { addInspector(to: window, collapsed: collapsed) }
    }

    private func addInspector(to window: NSWindow, collapsed: Bool) {
        ensureSplit(in: window)

        let content = InspectorView(model: model)
        let hosting = NSHostingController(rootView: content)
        self.hosting = hosting
        // The pane follows the window's height and never sets it.
        hosting.sizingOptions = []
        hosting.view.setFrameSize(NSSize(width: 300, height: 100))
        let inspector = NSSplitViewItem(inspectorWithViewController: hosting)
        inspector.minimumThickness = 260
        inspector.maximumThickness = 420
        inspector.canCollapse = true
        // Setting `collapsed` before the item joins the controller pins
        // its first layout (SPEC §4.1: hidden unless toggled on).
        inspector.isCollapsed = collapsed
        inspectorItem = inspector
        // The inspector belongs immediately next to the main view; the
        // Notes sidebar, when present, sits beyond it.
        splitController?.insertSplitViewItem(inspector, at: slidesItem == nil ? 1 : 2)
    }

    private func teardownIfEmpty() {
        guard splitController != nil, inspectorItem == nil, notesItem == nil, slidesItem == nil,
            let window = host?.window
        else { return }
        keepingSize(of: window) { teardown(window) }
    }

    private func teardown(_ window: NSWindow) {
        let mainView = mainController?.view.subviews.first
        mainView?.removeFromSuperview()
        window.contentViewController = nil
        if let mainView {
            window.contentView = mainView
        }
        splitController = nil
        mainController = nil
    }

    /// The view-mode swap's landing pad (⌘1/⌘2/⌘3): with any pane
    /// installed the main item's view changes in place; without it the
    /// host assigns `window.contentView` directly.
    func setMainView(_ view: NSView) {
        guard let container = mainController?.view else { return }
        for old in container.subviews where old !== view { old.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = [.width, .height]
        view.frame = container.bounds
        if view.superview !== container { container.addSubview(view) }
    }

    /// The look on the canvas in the words of a style patch.
    static func patch(showing style: ResolvedNodeStyle) -> NodeStylePatch {
        /// A tint is not a color anyone picked.
        func hex(_ color: CGColor?) -> String? {
            guard let color, color.alpha > 0.99 else { return nil }
            return NSColor(cgColor: color)?.hexString
        }
        var patch = NodeStylePatch()
        patch.shape = style.shape
        patch.fill = hex(style.fillColor)
        patch.borderColor = hex(style.borderColor)
        patch.borderWidth = style.borderWidth
        patch.borderDash = style.borderDash
        patch.cornerRadius = style.cornerRadius
        patch.padding = style.paddingWidth
        patch.fontSize = style.font.size
        patch.fontWeight = style.font.weight
        patch.fontItalic = style.font.italic
        patch.textColor = hex(style.textColor)
        patch.alignment =
            switch style.textAlignment {
            case .leading: "left"
            case .center: "center"
            case .trailing: "right"
            }
        patch.minWidth = style.minWidth
        patch.maxWidth = style.maxWidth
        return patch
    }

    // MARK: refresh (after every model or selection change)

    func refresh() {
        guard let host, let store = host.store else { return }
        let canvasSelection = host.canvas.selection.sorted()
        var nodes: [InspectorModel.SelectedNode] = []
        for id in canvasSelection {
            guard let node = store.model.nodes[id] else { continue }
            let level = Self.level(of: id, in: store.model)
            nodes.append(
                InspectorModel.SelectedNode(
                    id: id, level: level, storedPatch: node.style,
                    shown: host.canvas.scene?.nodes[id].map { Self.patch(showing: $0.style) } ?? NodeStylePatch()))
        }
        model.selectedNodes = nodes

        // F-REL-1/2: the canvas's connection and boundary selections
        // drive the Style tab's context. Sorted for deterministic
        // multi-selection snapshots.
        let connectionIDs = host.canvas.selectedConnectionIDs.sorted()
        model.selectedConnections =
            connectionIDs.compactMap { id in
                store.model.connections?.first { $0.id == id }
            }
        let boundaryIDs = host.canvas.selectedBoundaryIDs.sorted()
        model.selectedBoundaries =
            boundaryIDs.compactMap { id in
                store.model.boundaries?.first { $0.id == id }
            }

        // F-LAY-3/4: structure is a root-tree property — the selection's
        // root carries it.
        let structureRoot = Self.rootID(
            of: canvasSelection.first ?? store.model.roots.first, in: store.model)
        model.structureRootID = structureRoot
        model.structureOverride = structureRoot.flatMap { store.model.nodes[$0]?.structure }

        model.themeID = store.model.theme?.id ?? BuiltInThemes.defaultID
        model.appearance = store.model.appearance ?? .auto
        model.rainbowOverride = store.model.theme?.overrides?.rainbowBranches
        model.nodeLook = store.model.theme?.overrides?.nodeLook
        model.canvasColorOverride = store.model.theme?.overrides?.canvasColor
        model.defaultThemeID = DocumentPreferences.defaultThemeID
        model.showsTagPills = host.showsTagPills
        model.showsMinimap =
            (UserDefaults.standard.object(forKey: DocumentWindowController.minimapDefaultsKey)
                as? Bool) ?? true
        model.showsContextualBar = ContextualBarController.isEnabled
        model.spacingPreset = DocumentPreferences.spacingPreset
        model.customSiblingGap = DocumentPreferences.customSiblingGap
        model.customLevelGap = DocumentPreferences.customLevelGap
        wireActions()
    }

    /// (Re)binds the model's mutation closures; called on refresh so
    /// every command runs against the current store.
    private func wireActions() {
        model.onStylePatch = { [weak self] patch in
            self?.performStyleCommand { .setStyle(ids: $0, patch: patch) }
        }
        model.onResetKeys = { [weak self] keys in
            self?.performStyleCommand { .resetStyle(ids: $0, keys: keys) }
        }
        model.onConnectionStyle = { [weak self] style in
            self?.performConnectionStyle(style)
        }
        model.onConnectionLabel = { [weak self] label in
            guard let self, let store = self.host?.store,
                let id = self.model.selectedConnections.first?.id,
                let connection = store.model.connections?.first(where: { $0.id == id }),
                let command = RelationCommands.setLabel(connection: connection, label: label)
            else { return }
            self.perform(command)
        }
        model.onBoundaryStyle = { [weak self] style in
            self?.performBoundaryStyle(style)
        }
        model.onBoundaryTitle = { [weak self] title in
            guard let self, let store = self.host?.store,
                let id = self.model.selectedBoundaries.first?.id,
                let boundary = store.model.boundaries?.first(where: { $0.id == id }),
                let command = RelationCommands.setBoundaryTitle(boundary: boundary, title: title)
            else { return }
            self.perform(command)
        }
        model.onStructure = { [weak self] structure in
            guard let self, let rootID = self.model.structureRootID else { return }
            self.perform(.setStructure(id: rootID, structure: structure))
        }
        model.onApplyTheme = { [weak self] id in
            self?.perform(.setTheme(id: id))
        }
        model.onPreviewTheme = { [weak self] id in
            guard let self, let host = self.host else { return }
            host.previewThemeID = id
            self.model.previewedThemeID = id
            host.updateScene(preserveCamera: true)
        }
        model.onNodeLook = { [weak self] look in
            self?.host?.setNodeLook(look)
        }
        model.onRainbowToggle = { [weak self] on in
            guard let self, let store = self.host?.store else { return }
            // An explicit document override either way (F-STY-8's
            // "toggle in the theme" — built-in themes are immutable
            // data, so the toggle persists as a stored override).
            var patch = store.model.theme?.overrides ?? ThemePatch()
            patch.rainbowBranches = on
            self.perform(.setThemeOverrides(overrides: patch))
        }
        model.onCanvasColor = { [weak self] hex in
            guard let self, let store = self.host?.store else { return }
            var patch = store.model.theme?.overrides ?? ThemePatch()
            patch.canvasColor = hex
            self.perform(.setThemeOverrides(overrides: patch))
        }
        model.onRecolorBranches = { [weak self] in
            guard let self, let store = self.host?.store else { return }
            let commands = store.model.roots.map { MapCommand.recolorBranches(rootID: $0, in: store.model) }
            if let grouped = self.grouped("Recolor Branches", commands) {
                self.perform(grouped)
            }
        }
        model.onAppearance = { [weak self] mode in
            self?.perform(.setAppearance(mode: mode ?? .auto))
        }
        model.onDefaultTheme = { id in
            DocumentPreferences.defaultThemeID = id
        }
        model.onSpacingPreset = { [weak self] preset in
            DocumentPreferences.spacingPreset = preset
            self?.model.spacingPreset = preset
            self?.host?.updateScene(preserveCamera: true)
        }
        model.onCustomGaps = { [weak self] sibling, level in
            DocumentPreferences.customSiblingGap = sibling
            DocumentPreferences.customLevelGap = level
            self?.model.customSiblingGap = sibling
            self?.model.customLevelGap = level
            self?.host?.updateScene(preserveCamera: true)
        }
        model.onShowsTagPills = { [weak self] on in
            guard let self, on != self.host?.showsTagPills else { return }
            self.host?.showTagPillsAction(nil)
            self.model.showsTagPills = on
        }
        model.onShowsMinimap = { [weak self] on in
            guard let self else { return }
            let defaults = UserDefaults.standard
            let key = DocumentWindowController.minimapDefaultsKey
            if (defaults.object(forKey: key) as? Bool ?? true) != on {
                defaults.set(on, forKey: key)
                self.host?.minimap?.preferredVisible = on
            }
            self.model.showsMinimap = on
        }
        model.onShowsContextualBar = { [weak self] on in
            UserDefaults.standard.set(on, forKey: DocumentPreferences.contextualBarKey)
            self?.model.showsContextualBar = on
            guard let self else { return }
            if on {
                self.host?.contextualBar.selectionDidChange()
            } else {
                self.host?.contextualBar.dismiss()
            }
        }
    }

    private func grouped(_ name: String, _ commands: [MapCommand]) -> MapCommand? {
        switch commands.count {
        case 0:
            nil
        case 1:
            commands[0]
        default:
            .group(name: name, commands: commands)
        }
    }

    private func performStyleCommand(_ make: ([String]) -> MapCommand) {
        guard !model.selectedIDs.isEmpty else { return }
        perform(make(model.selectedIDs))
    }

    /// One relation-style pick for every selected connection — a
    /// grouped `editConnection` per changed record (one undo step).
    private func performConnectionStyle(_ style: ConnectionStyle?) {
        guard let store = host?.store else { return }
        let ids = Set(model.selectedConnections.map(\.id))
        let commands = (store.model.connections ?? [])
            .filter { ids.contains($0.id) }
            .compactMap { RelationCommands.setConnectionStyle(connection: $0, style: style) }
        if let grouped = grouped("Style Connection", commands) {
            perform(grouped)
        }
    }

    /// The boundary twin of `performConnectionStyle` (F-REL-2).
    private func performBoundaryStyle(_ style: ConnectionStyle?) {
        guard let store = host?.store else { return }
        let ids = Set(model.selectedBoundaries.map(\.id))
        let commands = (store.model.boundaries ?? [])
            .filter { ids.contains($0.id) }
            .compactMap { RelationCommands.setBoundaryStyle(boundary: $0, style: style) }
        if let grouped = grouped("Style Boundary", commands) {
            perform(grouped)
        }
    }

    /// One `MapStore.perform` = one undo step; after it the host
    /// rebuilds the scene through its own change pipeline.
    func perform(_ command: MapCommand) {
        guard let store = host?.store else { return }
        try? store.perform(command)
    }

    // MARK: helpers

    private static func level(of id: String, in model: MapModel) -> Int {
        var level = 0
        var current = id
        while let parent = model.nodes[current]?.parent, parent != current {
            level += 1
            current = parent
        }
        return level
    }

    private static func rootID(of id: String?, in model: MapModel) -> String? {
        guard let id, model.nodes[id] != nil else { return nil }
        var current = id
        while let parent = model.nodes[current]?.parent {
            current = parent
        }
        return current
    }
}

extension InspectorPaneController {
    /// Installs the persistent Notes sidebar into the shared split,
    /// creating the split around the current content view if needed.
    func installNotesPane(_ viewController: NSViewController, collapsed: Bool) {
        guard let host, let window = host.window else { return }
        if notesItem == nil {
            let item = NSSplitViewItem(sidebarWithViewController: viewController)
            item.minimumThickness = 260
            item.maximumThickness = 460
            item.canCollapse = true
            item.isCollapsed = collapsed
            notesItem = item
            keepingSize(of: window) {
                ensureSplit(in: window)
                splitController?.addSplitViewItem(item)
            }
        } else {
            notesItem?.isCollapsed = collapsed
        }
    }

    /// Removes the Notes sidebar; restores the plain content view when
    /// no pane remains.
    func removeNotesPane() {
        guard let split = splitController, let item = notesItem else { return }
        split.removeSplitViewItem(item)
        notesItem = nil
        teardownIfEmpty()
    }

    /// Shows or hides the Slides sidebar (F-PRE-2) before the map, which
    /// makes room for it.
    func showSlidesPane(_ viewController: NSViewController?) {
        guard let window = host?.window, let canvas = host?.canvas else { return }
        func left() -> CGFloat? { canvas.window.map { _ in canvas.convert(NSPoint.zero, to: nil).x } }
        let before = left()
        defer {
            // The map holds still on screen while the pane covers or
            // uncovers its left edge.
            window.layoutIfNeeded()
            if let before, let after = left() { canvas.camera.origin.x += (after - before) / canvas.camera.scale }
        }
        if let viewController {
            guard slidesItem == nil else { return }
            let item = NSSplitViewItem(viewController: viewController)
            item.minimumThickness = SlidesSidebarController.width
            item.maximumThickness = SlidesSidebarController.width
            item.canCollapse = true
            slidesItem = item
            keepingSize(of: window) {
                ensureSplit(in: window)
                splitController?.insertSplitViewItem(item, at: 0)
            }
        } else if let item = slidesItem {
            splitController?.removeSplitViewItem(item)
            slidesItem = nil
            teardownIfEmpty()
        }
    }
}
