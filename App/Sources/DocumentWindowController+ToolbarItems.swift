import AppKit

/// SPEC §4.1's completed toolbar: the view switcher, the content group
/// (Media, Task, Note, Connection), Focus, Search, the sidebar toggles
/// and the ⋯ pull-down. Every item routes to the EXISTING first-
/// responder action the menu and keyboard already use, so no behaviour
/// lives here — only wiring and validation by selection. Split out of
/// DocumentWindowController+Toolbar.swift to keep both files reviewable.
@MainActor
extension DocumentWindowController {
    /// The items this file builds; nil means "not mine" and the caller
    /// falls through to the original factory switch.
    func supplementaryToolbarItem(
        for identifier: NSToolbarItem.Identifier
    ) -> NSToolbarItem? {
        switch identifier {
        case .viewSwitcher:
            return viewSwitcherItem()
        case .media:
            return borderedItem(
                identifier: .media, label: "Media", symbol: "photo.on.rectangle",
                tooltip: "Add a sticker, emoji, image or SF Symbol (⇧⌘M)",
                action: #selector(mediaAction(_:)))
        case .task:
            return borderedItem(
                identifier: .task, label: "Task", symbol: "checkmark.circle",
                tooltip: "Turn the selection into tasks (⇧⌘T)",
                action: #selector(toggleTaskAction(_:)))
        case .note:
            return borderedItem(
                identifier: .note, label: "Note", symbol: "note.text",
                tooltip: "Edit the selection's note (⇧⌘K)",
                action: #selector(noteAction(_:)))
        case .connection:
            return borderedItem(
                identifier: .connection, label: "Connection",
                symbol: "arrow.triangle.branch",
                tooltip: "Connect the selected nodes (⌘L)",
                action: #selector(addConnectionAction(_:)))
        case .focus:
            return borderedItem(
                identifier: .focus, label: "Focus", symbol: "scope",
                tooltip: "Focus on the selected branch (⇧⌘F)",
                action: #selector(focusModeAction(_:)))
        case .search:
            return borderedItem(
                identifier: .search, label: "Search", symbol: "magnifyingglass",
                tooltip: "Find in this map (⌘F)",
                action: #selector(findAction(_:)))
        case .inspector:
            return borderedItem(
                identifier: .inspector, label: "Inspector", symbol: "sidebar.right",
                tooltip: "Show or hide the inspector (⌥⌘I)",
                action: #selector(toggleInspectorAction(_:)))
        case .notesSidebar:
            return borderedItem(
                identifier: .notesSidebar, label: "Notes", symbol: "text.quote",
                tooltip: "Show or hide the Notes sidebar (⌥⌘N)",
                action: #selector(toggleNotesSidebarAction(_:)))
        case .more:
            return moreMenuItem()
        default:
            return nil
        }
    }

    /// The nil-target validation for this file's items. Returns nil for
    /// identifiers owned by the original toolbar factory.
    func validateSupplementaryToolbarItem(_ item: NSToolbarItem) -> Bool? {
        switch item.itemIdentifier {
        case .viewSwitcher:
            syncViewSwitcher()
            return true
        case .media:
            return mediaAndNoteEnabled
        case .task:
            return !canvas.isEditing && !canvas.selection.isEmpty
        case .note:
            return mediaAndNoteEnabled
        case .connection:
            // Two selected nodes connect directly; one selected node
            // starts the canvas's pending click, which needs a visible
            // canvas (outline-only mode cannot complete it).
            return canvas.selection.count == 2
                || (canvas.selection.count == 1 && isCanvasPaneVisible)
        case .focus:
            // Focus dims and fits the canvas, so it is meaningful only
            // where the map pane is on screen.
            return document != nil && window != nil && isCanvasPaneVisible
        case .search, .more:
            return document != nil && window != nil
        case .inspector, .notesSidebar:
            return true
        default:
            return nil
        }
    }

    /// Media and Note both need a node-anchored popover anchor: the
    /// canvas node in Map/Side-by-side, the outline row in ⌘2.
    private var mediaAndNoteEnabled: Bool {
        guard !canvas.isEditing, let id = canvas.selection.sorted().first else { return false }
        return selectionPopoverAnchor(id: id) != nil
    }

    // MARK: view switcher (⌘1 / ⌘2 / ⌘3)

    private func viewSwitcherItem() -> NSToolbarItem {
        let control = NSSegmentedControl(
            images: [
                NSImage(systemSymbolName: "map", accessibilityDescription: "Map") ?? NSImage(),
                NSImage(systemSymbolName: "list.bullet.indent", accessibilityDescription: "Outline")
                    ?? NSImage(),
                NSImage(
                    systemSymbolName: "rectangle.split.2x1",
                    accessibilityDescription: "Side by Side") ?? NSImage(),
            ],
            trackingMode: .selectOne,
            target: self,
            action: #selector(viewSwitcherChanged(_:)))
        control.segmentStyle = .texturedRounded
        control.selectedSegment = 0
        control.toolTip = "Switch between Map, Outline and Side-by-side"
        control.setToolTip("Map (⌘1)", forSegment: 0)
        control.setToolTip("Outline (⌘2)", forSegment: 1)
        control.setToolTip("Side by Side (⌘3)", forSegment: 2)
        control.setAccessibilityLabel("View")
        control.sizeToFit()

        let item = NSToolbarItem(itemIdentifier: .viewSwitcher)
        item.label = "View"
        item.paletteLabel = "View Switcher"
        item.toolTip = "Switch between Map, Outline and Side-by-side (⌘1/⌘2/⌘3)"
        item.view = control
        return item
    }

    @objc private func viewSwitcherChanged(_ sender: NSSegmentedControl) {
        switch sender.selectedSegment {
        case 1: applyViewMode(.outline)
        case 2: applyViewMode(.sideBySide)
        default: applyViewMode(.map)
        }
        syncViewSwitcher()
    }

    /// The control's face follows the active mode (a menu ⌘1/⌘2/⌘3 or a
    /// restored sidecar also moves it).
    func syncViewSwitcher() {
        let index =
            switch activeViewMode {
            case .map: 0
            case .outline: 1
            case .sideBySide: 2
            }
        for item in documentToolbar?.items ?? [] where item.itemIdentifier == .viewSwitcher {
            (item.view as? NSSegmentedControl)?.selectedSegment = index
        }
    }

    // MARK: More (⋯)

    /// Study, Boundary, Summary and Export… — the §4.1 overflow. The
    /// menu items target the responder chain exactly like the main menu
    /// items, so their validation is the menu's own.
    private func moreMenuItem() -> NSToolbarItem {
        let menu = NSMenu(title: "More")
        menu.addItem(
            moreItem(
                "Study", #selector(showStudyDashboardAction(_:)), symbol: "graduationcap"))
        menu.addItem(.separator())
        menu.addItem(moreItem("Boundary", #selector(addBoundaryAction(_:)), symbol: "rectangle.dashed"))
        menu.addItem(moreItem("Summary", #selector(addSummaryAction(_:)), symbol: "text.append"))
        menu.addItem(.separator())
        menu.addItem(moreItem("Export…", #selector(exportAction(_:)), symbol: "square.and.arrow.up"))

        let item = NSMenuToolbarItem(itemIdentifier: .more)
        item.label = "More"
        item.paletteLabel = "More"
        item.toolTip = "Study, boundary, summary and export"
        item.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "More")
        item.menu = menu
        return item
    }

    private func moreItem(_ title: String, _ action: Selector, symbol: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.target = nil
        return item
    }
}
