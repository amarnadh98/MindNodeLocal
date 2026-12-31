import AppKit
import CanvasKit
import MapCore

// The menu bar, split out of AppDelegate.swift: one builder per top-level
// menu plus the small submenu helpers, so no single function carries the
// whole bar (and no function trips swiftlint's length or complexity
// limits). Titles, key equivalents, order and selectors are unchanged.

// Menu-building helpers, split out to keep the class body small.
extension AppDelegate {
    /// The whole menu bar. Internal (not private) so hosted tests can
    /// install the menu: the test host never finishes launching, so
    /// `applicationDidFinishLaunching` has not run when the palette's
    /// menu walk needs it. In a real launch the menu is set there.
    func buildMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let menus: [NSMenuItem] = [
            appMenuItem(),
            fileMenuItem(),
            editMenuItem(),
            insertMenuItem(),
            selectMenuItem(),
            foldMenuItem(),
            aiMenuItem(),
            formatMenuItem(),
            drawMenuItem(),
            viewMenuItem(),
            studyMenuItem(),
            windowMenuItem(),
            helpMenuItem(),
        ]
        for menuItem in menus {
            mainMenu.addItem(menuItem)
        }
        return mainMenu
    }

    // MARK: top-level menus

    /// File: documents, import/export, presentation, printing and Close.
    private func fileMenuItem() -> NSMenuItem {
        menu(
            "File",
            [
                item("New", #selector(NSDocumentController.newDocument(_:)), "n"),
                item("New Diagram", #selector(AppDelegate.newDiagramAction(_:)), "N", modifiers: [.command, .shift]),
                item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"),
                RecentDocumentsMenu.shared.makeItem(),
                // F-IO: foreign files import as new untitled documents.
                item("Import…", #selector(AppDelegate.importAction(_:)), ""),
                // F-QEN-1: the capture panel, also reachable by the
                // global ⌃⌥Space hotkey (registered in-app via
                // Carbon — ADR-0020).
                quickEntryMenuItem(),
                .separator(),
                // F-IO export UI: ⌥⌘E (SPEC §5.17).
                item(
                    "Export…", #selector(DocumentWindowController.exportAction(_:)), "e",
                    modifiers: [.command, .option]),
                .separator(),
                item("Save", #selector(NSDocument.save(_:)), "s"),
                item("Save As…", #selector(NSDocument.saveAs(_:)), "S"),
            ]
                // F-DOC-1: Versions browser, Duplicate and Lock ride
                // NSDocument's own actions; validation lives with the
                // window controller.
                + documentSafetyItems() + [.separator()]
                // M6 (F-PRE-1/4): present the map; ⌘⏎ resumes a run
                // paused into live edit (its item validates only
                // then, so ⌘⏎ keeps its editing meaning).
                + presentationMenuItems() + printMenuItems() + [
                    item("Close", #selector(NSWindow.performClose(_:)), "w")
                ])
    }

    /// Edit: undo, clipboard content, find, the create/edit grammar and
    /// the structural moves.
    private func editMenuItem() -> NSMenuItem {
        menu(
            "Edit",
            [
                item("Undo", Selector(("undo:")), "z"),
                item("Redo", Selector(("redo:")), "Z"),
                .separator(),
                // F-EDT-9: the standard selectors ride the responder
                // chain — while a node edits, the overlay text view
                // answers cut:/copy:/paste: itself.
                item("Cut", #selector(NSText.cut(_:)), "x"),
                item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"),
                item(
                    "Paste with Style",
                    #selector(NSText.paste(_:)),
                    "v", modifiers: [.command, .option, .shift]),
                // F-REL-5: the selected node's cross-map link
                // (x-arbor://open?doc=…&node=…).
                item(
                    "Copy Node Link",
                    #selector(DocumentWindowController.copyNodeLinkAction(_:)),
                    "c", modifiers: [.command, .control]),
                .separator(),
                // F-FOC-3 (SPEC §6.1 Find): the standard find bar
                // with replace, next/previous (wrap-around) and
                // use-selection-for-find. The actions live on the
                // window controller (DocumentWindowController+FocusFind).
                findSubmenu(),
                .separator(),
                // Edit title (F-EDT-2): ⏎/⌘⏎ are the Add-Sibling keys
                // in the menu; F2 is unambiguous.
                item(
                    "Edit Title",
                    #selector(DocumentWindowController.editTitleAction(_:)),
                    "\u{f705}", modifiers: []),
                .separator(),
                // Create (F-EDT-1) and edit (F-EDT-4/9) keys per SPEC §6.1.
                item(
                    "Add Child",
                    #selector(DocumentWindowController.addChildAction(_:)),
                    "\t", modifiers: []),
                item(
                    "Add Sibling Below",
                    #selector(DocumentWindowController.addSiblingBelowAction(_:)),
                    "\r", modifiers: []),
                item(
                    "Add Sibling Above",
                    #selector(DocumentWindowController.addSiblingAboveAction(_:)),
                    "\r", modifiers: [.option]),
                item(
                    "Insert Parent",
                    #selector(DocumentWindowController.insertParentAction(_:)),
                    "\t", modifiers: [.option]),
                item(
                    "New Root",
                    #selector(DocumentWindowController.addRootAction(_:)),
                    "\r", modifiers: [.shift]),
                .separator(),
                item(
                    "Delete",
                    #selector(DocumentWindowController.deleteSubtreeAction(_:)),
                    "\u{7f}", modifiers: []),
                item(
                    "Delete",
                    #selector(DocumentWindowController.deleteSubtreeAction(_:)),
                    "\u{f728}", modifiers: [], hidden: true),
                item(
                    "Delete Node Only",
                    #selector(DocumentWindowController.deleteNodeOnlyAction(_:)),
                    "\u{7f}", modifiers: [.option]),
                .separator(),
                item("Move Up", #selector(DocumentWindowController.reorderUpAction(_:)), "\u{f700}"),
                item("Move Down", #selector(DocumentWindowController.reorderDownAction(_:)), "\u{f701}"),
                item("Promote", #selector(DocumentWindowController.promoteAction(_:)), "\u{f702}"),
                item("Demote", #selector(DocumentWindowController.demoteAction(_:)), "\u{f703}"),
                item("Duplicate", #selector(DocumentWindowController.duplicateAction(_:)), "d"),
                item(
                    "Detach",
                    #selector(DocumentWindowController.detachAction(_:)),
                    "d", modifiers: [.command, .shift]),
                .separator(),
                // F-EDT-11 (SPEC §6.1 Move, SPEC §9): Balance Map
                // (⌥⌘B), Sort Children (⌃⌥⌘A and its variants),
                // Reset Position (⌃⌘R) and the Pin Side radios —
                // one MapStore command per action (a multi-selection
                // is one grouped step).
                item(
                    "Balance Map",
                    #selector(DocumentWindowController.balanceMapAction(_:)),
                    "b", modifiers: [.command, .option]),
                item(
                    "Reset Position",
                    #selector(DocumentWindowController.resetPositionAction(_:)),
                    "r", modifiers: [.control, .command]),
                sortChildrenMenuItem(),
                pinSideMenuItem(),
            ])
    }

    /// Select: spatial moves, root cycling, scopes and jumps.
    private func selectMenuItem() -> NSMenuItem {
        menu(
            "Select",
            [
                // F-CAN-4's spatial moves. The keys themselves are
                // keyDown-only: AppKit treats unmodified arrow
                // equivalents as menu-tracking keys (see
                // CanvasView+Navigation.swift), so the items carry
                // no equivalents — the moves stay menu-reachable
                // (§14.1) all the same.
                item(
                    "Move Selection Up", #selector(CanvasView.navigateUpAction(_:)), ""),
                item(
                    "Move Selection Down", #selector(CanvasView.navigateDownAction(_:)), ""),
                item(
                    "Move Selection Left", #selector(CanvasView.navigateLeftAction(_:)), ""),
                item(
                    "Move Selection Right", #selector(CanvasView.navigateRightAction(_:)), ""),
                item(
                    "Extend Selection Up", #selector(CanvasView.extendUpAction(_:)), "",
                    hidden: true),
                item(
                    "Extend Selection Down", #selector(CanvasView.extendDownAction(_:)), "",
                    hidden: true),
                item(
                    "Extend Selection Left", #selector(CanvasView.extendLeftAction(_:)), "",
                    hidden: true),
                item(
                    "Extend Selection Right", #selector(CanvasView.extendRightAction(_:)), "",
                    hidden: true),
                .separator(),
                // ⌃⌥N / ⌃⌥P (§6.1 Select).
                item(
                    "Next Root", #selector(CanvasView.nextRootAction(_:)), "n",
                    modifiers: [.control, .option]),
                item(
                    "Previous Root", #selector(CanvasView.previousRootAction(_:)), "p",
                    modifiers: [.control, .option]),
                .separator(),
                item("Select All", #selector(DocumentWindowController.selectAllAction(_:)), "a"),
                item(
                    "Select Children", #selector(DocumentWindowController.selectChildrenAction(_:)),
                    "a", modifiers: [.command, .option]),
                item("Select Root", #selector(DocumentWindowController.selectRootAction(_:)), "r"),
                .separator(),
                item(
                    "Jump to Selection", #selector(CanvasView.jumpToSelectionAction(_:)), "j"),
                // F-REL-1: with a connection selected, jump to its
                // endpoints.
                item(
                    "Jump to Connection Start",
                    #selector(CanvasView.jumpToConnectionStartAction(_:)),
                    "l", modifiers: [.command, .control]),
                item(
                    "Jump to Connection End",
                    #selector(CanvasView.jumpToConnectionEndAction(_:)),
                    "l", modifiers: [.command, .shift]),
                item(
                    "Deselect", #selector(DocumentWindowController.deselectAction(_:)),
                    "\u{1b}", modifiers: []),
            ])
    }

    /// Fold: the three folding actions and the Show Levels radios.
    private func foldMenuItem() -> NSMenuItem {
        menu(
            "Fold",
            [
                // F-LAY-14, §6.1 Fold: each action is one grouped
                // `setFolded` command — one undo step.
                item(
                    "Fold/Unfold", #selector(DocumentWindowController.toggleFoldAction(_:)),
                    ".", modifiers: [.option]),
                item(
                    "Fold with Siblings",
                    #selector(DocumentWindowController.foldWithSiblingsAction(_:)),
                    ".", modifiers: [.command, .option]),
                item(
                    "Unfold One Level",
                    #selector(DocumentWindowController.unfoldOneLevelAction(_:)),
                    ".", modifiers: [.control, .option]),
                .separator(),
                item(
                    "Show Levels 1", #selector(DocumentWindowController.showLevelsAction(_:)),
                    "1", modifiers: [.control], tag: 1),
                item(
                    "Show Levels 2", #selector(DocumentWindowController.showLevelsAction(_:)),
                    "2", modifiers: [.control], tag: 2),
                item(
                    "Show Levels 3", #selector(DocumentWindowController.showLevelsAction(_:)),
                    "3", modifiers: [.control], tag: 3),
                item(
                    "Show Levels 4", #selector(DocumentWindowController.showLevelsAction(_:)),
                    "4", modifiers: [.control], tag: 4),
                item(
                    "Show Levels 5", #selector(DocumentWindowController.showLevelsAction(_:)),
                    "5", modifiers: [.control], tag: 5),
                item(
                    "Show All Levels", #selector(DocumentWindowController.showLevelsAction(_:)),
                    "0", modifiers: [.control], tag: 0),
            ])
    }

    /// AI: expand/generate, the F-AI-4 helpers and the cloud opt-out.
    private func aiMenuItem() -> NSMenuItem {
        menu(
            "AI",
            [
                // F-AI-2: ⌘. expands the selected node; pressed
                // again while ghosts are showing it regenerates.
                // The whole menu hides when AI is off (F-AI-1) —
                // AIController.validateMenuItem drives item
                // visibility, the submenu title hides via the
                // delegate below.
                item(
                    "Expand Node", #selector(DocumentWindowController.aiExpandAction(_:)),
                    "."),
                item(
                    "Generate Map From…",
                    #selector(DocumentWindowController.generateMapAction(_:)), ""),
                .separator(),
                // F-AI-4 (P2) helpers: each is one undo step,
                // author "ai".
                item(
                    "Summarize Branch to Note",
                    #selector(DocumentWindowController.aiSummarizeBranchAction(_:)), ""),
                item(
                    "Rewrite Titles Concisely",
                    #selector(DocumentWindowController.aiRewriteTitlesAction(_:)), ""),
                item(
                    "Suggest Document Title",
                    #selector(DocumentWindowController.aiSuggestTitleAction(_:)), ""),
                .separator(),
                // SPEC §12: the per-document cloud opt-out, one
                // undoable command.
                item(
                    "Never Send to Cloud AI",
                    #selector(DocumentWindowController.aiToggleNeverSendToCloudAction(_:)), ""),
            ])
    }

    /// Format: rich text, the theme door and the style/content sections.
    private func formatMenuItem() -> NSMenuItem {
        menu(
            "Format",
            [
                // F-EDT-7: rich-text titles. The actions live on the
                // editing overlay's text view (CanvasKit), reached
                // through the responder chain while a node edits.
                item("Bold", NSSelectorFromString("toggleBoldAction:"), "b"),
                item("Italic", NSSelectorFromString("toggleItalicAction:"), "i"),
                item("Underline", NSSelectorFromString("toggleUnderlineAction:"), "u"),
                .separator(),
                // F-STY-4's discoverable door: every theme, one
                // undoable `setTheme` per choice, live hover
                // preview, the editor and the inspector doors —
                // the helper lives in AppDelegate+ThemeMenu.
                themeMenuItem(),
            ]
                // M2 (F-STY-1/3/8): node shapes, the reset-to-theme
                // and Recolor Branches — every item routes to ONE
                // MapStore command through the window controller.
                + styleFormatItems()
                + contentFormatItems())
    }

    /// View: the view modes, outline options, zoom, the sidebars and the
    /// focus/palette doors.
    private func viewMenuItem() -> NSMenuItem {
        menu(
            "View",
            [
                // F-OUT-1: the three document view modes; the
                // window controller swaps the content view.
                item(
                    "Map", #selector(DocumentWindowController.showMapViewAction(_:)), "1"),
                item(
                    "Outline", #selector(DocumentWindowController.showOutlineViewAction(_:)),
                    "2"),
                item(
                    "Side by Side",
                    #selector(DocumentWindowController.showSideBySideViewAction(_:)), "3"),
                // F-OUT-5: inline notes/images/tags and the
                // open-tasks-only filter, persisted per user.
                outlineOptionsMenuItem(),
                .separator(),
                item("Zoom In", #selector(CanvasView.zoomInAction(_:)), "+"),
                item("Zoom In", #selector(CanvasView.zoomInAction(_:)), "=", hidden: true),
                item("Zoom Out", #selector(CanvasView.zoomOutAction(_:)), "-"),
                item("Actual Size", #selector(CanvasView.actualSizeAction(_:)), "0"),
                item("Zoom to Fit", #selector(CanvasView.zoomToFitAction(_:)), "9"),
                item(
                    "Zoom to Selection", #selector(CanvasView.zoomToSelectionAction(_:)),
                    "0", modifiers: [.command, .option]),
                .separator(),
                // F-CAN-6: the minimap toggle, persisted per user in
                // UserDefaults; the checkmark mirrors the preference
                // (auto-hide applies only while the whole map fits).
                item(
                    "Minimap", #selector(DocumentWindowController.toggleMinimapAction(_:)),
                    "m", modifiers: [.command, .option]),
                // SPEC §4.1/§6.1: the inspector is hidden by
                // default; ⌥⌘I toggles it (visibility persisted).
                item(
                    "Toggle Inspector", #selector(DocumentWindowController.toggleInspectorAction(_:)),
                    "i", modifiers: [.command, .option]),
                // F-CNT-1: the persistent Notes sidebar, a trailing
                // split item like the inspector (⌥⌘N, no collision;
                // visibility persisted).
                notesSidebarMenuItem(),
                // SPEC §4.1: the status strip under the canvas.
                statusBarMenuItem(),
                item(
                    "Show Drawing Tools",
                    #selector(DocumentWindowController.toggleDrawingToolsAction(_:)), ""),
                // F-FOC (SPEC §6.1 View + Find): Focus dims and
                // fits the selected branch; Zen clears the stage;
                // Quick Open / the command palette fuzzy-jump. Quick
                // Open is ⇧⌘O (Xcode's "Open Quickly"): ⌘P stays the
                // macOS-standard Print (F-INT-9, ADR-0013).
                item(
                    "Focus Mode", #selector(DocumentWindowController.focusModeAction(_:)),
                    "F", modifiers: [.command, .shift]),
                item(
                    "Zen Mode", #selector(DocumentWindowController.zenModeAction(_:)),
                    "f", modifiers: [.command, .control]),
                .separator(),
                item(
                    "Quick Open", #selector(DocumentWindowController.quickOpenAction(_:)),
                    "O", modifiers: [.command, .shift]),
                item(
                    "Command Palette", #selector(DocumentWindowController.commandPaletteAction(_:)),
                    "P", modifiers: [.command, .shift]),
                .separator(),
                // M6 (F-PRE-2): the Slides sidebar, hidden by
                // default (§6.1 View: Sidebar ⌃⌘S).
                item(
                    "Slides Sidebar", #selector(DocumentWindowController.toggleSlidesSidebarAction(_:)),
                    "s", modifiers: [.control, .command]),
                // F-STD-6: the mastery overlay, persisted like the
                // minimap; pure view state, never dirties the document.
                item(
                    "Mastery Overlay", #selector(DocumentWindowController.toggleMasteryOverlayAction(_:)),
                    "h", modifiers: [.command, .option]),
                .separator(),
                // F-TAG-1: the tag pills under titles are
                // toggleable per user; the checkmark mirrors the
                // persisted preference.
                item(
                    "Show Tag Pills", #selector(DocumentWindowController.showTagPillsAction(_:)),
                    ""),
                // F-STY-6: the per-document appearance override. The
                // radios validate against the model (checkmark) and
                // perform ONE `setAppearance` command.
                appearanceMenuItem(),
            ])
    }

    /// Window: Library plus AppKit's own window commands.
    private func windowMenuItem() -> NSMenuItem {
        menu(
            "Window",
            [
                item(
                    "Library", #selector(AppDelegate.showLibraryAction(_:)),
                    "L", modifiers: [.command, .shift]),
                .separator(),
                item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                item("Zoom", #selector(NSWindow.performZoom(_:)), ""),
                .separator(),
                item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), ""),
            ])
    }

    // MARK: submenus and items

    /// F-CNT-1: View ▸ Notes Sidebar (⌥⌘N) — the persistent trailing
    /// note editor, visibility persisted like the inspector's.
    private func notesSidebarMenuItem() -> NSMenuItem {
        item(
            "Notes Sidebar", #selector(DocumentWindowController.toggleNotesSidebarAction(_:)),
            "n", modifiers: [.command, .option])
    }

    /// SPEC §4.1: View ▸ Show Status Bar. No key equivalent — the
    /// toggle is macro-free and cannot collide with the §6.1 map.
    private func statusBarMenuItem() -> NSMenuItem {
        item(
            "Show Status Bar",
            #selector(DocumentWindowController.toggleStatusBarAction(_:)), "")
    }

    /// M2 (F-STY-1/3/8, SPEC §6.1): the Format ▸ Style section — every
    /// node shape (the item's tag is its `NodeShape.allCases` index),
    /// Reset to Theme and Recolor Branches. All three validate by
    /// selection through the window controller's inspector helper.
    private func styleFormatItems() -> [NSMenuItem] {
        let shapes = NSMenuItem()
        shapes.title = "Shape"
        let shapeMenu = NSMenu(title: "Shape")
        for (index, shape) in NodeShape.allCases.enumerated() {
            let entry = item(
                shapeMenuName(shape), #selector(DocumentWindowController.applyShapeAction(_:)), "")
            entry.tag = index
            shapeMenu.addItem(entry)
        }
        shapes.submenu = shapeMenu
        return [
            item(
                "Switch Box/Line",
                #selector(DocumentWindowController.toggleNodeShapeAction(_:)),
                "l", modifiers: [.command, .option]),
            shapes,
            item(
                "Copy Style", #selector(DocumentWindowController.copyStyleAction(_:)),
                "c", modifiers: [.command, .option]),
            item(
                "Paste Style", #selector(DocumentWindowController.pasteStyleAction(_:)),
                "v", modifiers: [.command, .option]),
            item(
                "Reset Style to Theme",
                #selector(DocumentWindowController.resetStyleAction(_:)), ""),
            .separator(),
            item(
                "Recolor Branches",
                #selector(DocumentWindowController.recolorBranchesAction(_:)), ""),
        ]
    }

    /// The presentation entries (Present ⌥⌘⏎, Resume ⌘⏎, Export Slides).
    private func presentationMenuItems() -> [NSMenuItem] {
        [
            item(
                "Present", #selector(DocumentWindowController.presentAction(_:)),
                "\r", modifiers: [.command, .option]),
            item(
                "Resume Presentation", #selector(DocumentWindowController.resumePresentationAction(_:)),
                "\r", modifiers: [.command]),
            item(
                "Export Slides as PDF…",
                #selector(DocumentWindowController.exportSlidesPDFAction(_:)), ""),
            .separator(),
        ]
    }

    /// F-INT-9: Print keeps the macOS-standard ⌘P (the Quick Open
    /// conflict was settled in ADR-0013 — Quick Open ⇧⌘O, Command
    /// Palette ⇧⌘P — so Page Setup carries no shortcut).
    private func printMenuItems() -> [NSMenuItem] {
        [
            item("Print…", #selector(NSDocument.printDocument(_:)), "p"),
            item("Page Setup…", #selector(NSDocument.runPageLayout(_:)), ""),
            .separator(),
        ]
    }

    /// F-OUT-5: the outline's display options. The item tags are the
    /// `OutlinePreferences.Option` raw values; validation puts the
    /// checkmark on each persisted state.
    private func outlineOptionsMenuItem() -> NSMenuItem {
        let submenu = NSMenu(title: "Outline Options")
        submenu.addItem(
            item(
                "Show Notes", #selector(DocumentWindowController.toggleOutlineOptionAction(_:)), "",
                tag: OutlinePreferences.Option.notes.rawValue))
        submenu.addItem(
            item(
                "Show Images", #selector(DocumentWindowController.toggleOutlineOptionAction(_:)), "",
                tag: OutlinePreferences.Option.images.rawValue))
        submenu.addItem(
            item(
                "Show Tags", #selector(DocumentWindowController.toggleOutlineOptionAction(_:)), "",
                tag: OutlinePreferences.Option.tags.rawValue))
        submenu.addItem(.separator())
        submenu.addItem(
            item(
                "Open Tasks Only",
                #selector(DocumentWindowController.toggleOutlineOptionAction(_:)), "",
                tag: OutlinePreferences.Option.openTasksOnly.rawValue))
        let menuItem = NSMenuItem()
        menuItem.title = "Outline Options"
        menuItem.submenu = submenu
        return menuItem
    }

    /// F-EDT-11's Sort Children submenu: the canonical ⌃⌥⌘A is on
    /// alphabetical (SPEC §6.1 Move); the task-state and tag variants
    /// are reachable here without their own keys. The item tags are the
    /// `ChildSortKey` order the action reads.
    private func sortChildrenMenuItem() -> NSMenuItem {
        let submenu = NSMenu(title: "Sort Children")
        submenu.addItem(
            item(
                "Alphabetically",
                #selector(DocumentWindowController.sortChildrenAction(_:)),
                "a", modifiers: [.command, .control, .option], tag: 0))
        submenu.addItem(
            item(
                "by Task State",
                #selector(DocumentWindowController.sortChildrenAction(_:)), "", tag: 1))
        submenu.addItem(
            item(
                "by Tag",
                #selector(DocumentWindowController.sortChildrenAction(_:)), "", tag: 2))
        let menuItem = NSMenuItem()
        menuItem.title = "Sort Children"
        menuItem.submenu = submenu
        return menuItem
    }

    /// F-EDT-11's Pin Side radios: the item tags are left / right /
    /// automatic, the same order `pinSideAction` reads. Validation puts
    /// the checkmark on the selection's shared side.
    private func pinSideMenuItem() -> NSMenuItem {
        let submenu = NSMenu(title: "Pin Side")
        submenu.addItem(
            item(
                "Left",
                #selector(DocumentWindowController.pinSideAction(_:)), "", tag: 0))
        submenu.addItem(
            item(
                "Right",
                #selector(DocumentWindowController.pinSideAction(_:)), "", tag: 1))
        submenu.addItem(
            item(
                "Automatic",
                #selector(DocumentWindowController.pinSideAction(_:)), "", tag: 2))
        let menuItem = NSMenuItem()
        menuItem.title = "Pin Side"
        menuItem.submenu = submenu
        return menuItem
    }

    private func shapeMenuName(_ shape: NodeShape) -> String {
        switch shape {
        case .roundedRect: "Rounded Rect"
        case .underline: "Underline"
        case .none: "Text Only"
        default: shape.rawValue.capitalized
        }
    }

    /// M3 content (SPEC §6.1 Content): notes, links, tasks and tags —
    /// the Format menu's section after the rich-text items, validated by
    /// selection (see DocumentWindowController's NSMenuItemValidation).
    private func contentFormatItems() -> [NSMenuItem] {
        [
            item(
                "Note",
                #selector(DocumentWindowController.noteAction(_:)),
                "K", modifiers: [.command, .shift]),
            item(
                "Link…",
                #selector(DocumentWindowController.linkAction(_:)),
                "k"),
            item(
                "Open Link",
                #selector(DocumentWindowController.openLinkAction(_:)),
                "K", modifiers: [.command, .option]),
            // F-REL-5: the selected node's backlinks from the library
            // index (the SPEC asks for an inspector section; ADR-0039
            // places it in a popover so it also works with the
            // inspector hidden).
            item(
                "Linked From…",
                #selector(DocumentWindowController.showLinkedFromAction(_:)),
                ""),
            .separator(),
            item(
                "Task on/off",
                #selector(DocumentWindowController.toggleTaskAction(_:)),
                "T", modifiers: [.command, .shift]),
            item(
                "Complete Task",
                #selector(DocumentWindowController.completeTaskAction(_:)),
                "T", modifiers: [.command, .control]),
            item(
                "Task Details…",
                #selector(DocumentWindowController.taskDetailsAction(_:)),
                ""),
            item(
                "Tags…",
                #selector(DocumentWindowController.tagsAction(_:)),
                "T", modifiers: [.command, .option]),
            .separator(),
            item(
                "Highlight Tag…",
                #selector(DocumentWindowController.tagHighlightAction(_:)),
                ""),
            item(
                "Highlight Tasks",
                #selector(DocumentWindowController.highlightTasksAction(_:)),
                ""),
            .separator(),
            // M3 media (SPEC §6.1 Content: "Media ⇧⌘M"): the picker
            // popover — Image, SF Symbols, Emoji and the Arbor sticker
            // set (F-CNT-2/3).
            item(
                "Media…",
                #selector(DocumentWindowController.mediaAction(_:)),
                "M", modifiers: [.command, .shift]),
            item(
                "Image…",
                #selector(DocumentWindowController.imageAction(_:)),
                ""),
            // F-CNT-8: the source anchor sheet.
            item(
                "Source…",
                #selector(DocumentWindowController.sourceAction(_:)),
                ""),
        ]
    }

    /// Insert (F-REL-1/2/3).
    private func insertMenuItem() -> NSMenuItem {
        menu(
            "Insert",
            [
                // F-REL-1: ⌘L enters connect mode from the single
                // selection (the next node click creates the
                // connection); with two selected it connects them.
                item(
                    "Connection",
                    #selector(DocumentWindowController.addConnectionAction(_:)),
                    "l"),
                // F-REL-2: a boundary around the selection's
                // grouped subtrees.
                item(
                    "Boundary",
                    #selector(DocumentWindowController.addBoundaryAction(_:)),
                    "g", modifiers: [.command, .option]),
                // F-REL-3: a summary over the selection's sibling
                // span — the summary node opens for editing.
                item(
                    "Summary",
                    #selector(DocumentWindowController.addSummaryAction(_:)),
                    "]", modifiers: [.command, .shift]),
            ])
    }

    /// Study (F-STD-1/2/4/6/7, SPEC §6.1).
    private func studyMenuItem() -> NSMenuItem {
        menu(
            "Study",
            [
                // F-STD-4: the three session scopes.
                item(
                    "Study Branch", #selector(DocumentWindowController.studyBranchAction(_:)), ""),
                item(
                    "Study Document", #selector(DocumentWindowController.studyDocumentAction(_:)), ""),
                item(
                    "Study Due", #selector(DocumentWindowController.studyDueAction(_:)),
                    "\r", modifiers: [.control, .command]),
                .separator(),
                // F-STD-5: spatial self-testing on the canvas.
                // ⌥⌘R is free (⌘R alone is Select ▸ Select Root).
                item(
                    "Recall", #selector(DocumentWindowController.recallAction(_:)),
                    "r", modifiers: [.command, .option]),
                .separator(),
                // F-STD-6.
                item(
                    "Study Weakest Branch",
                    #selector(DocumentWindowController.studyWeakestBranchAction(_:)), ""),
                // F-STD-7.
                item(
                    "Show Dashboard", #selector(DocumentWindowController.showStudyDashboardAction(_:)),
                    ""),
                .separator(),
                // F-STD-1: the deck toggle and the card policy radio
                // group (tags: 1 Card, 2 Not a Card, 3 Auto).
                item(
                    "Make Study Deck", #selector(DocumentWindowController.makeStudyDeckAction(_:)),
                    "s", modifiers: [.command, .option]),
                item(
                    "Card", #selector(DocumentWindowController.setCardPolicyAction(_:)), "", tag: 1),
                item(
                    "Not a Card", #selector(DocumentWindowController.setCardPolicyAction(_:)), "", tag: 2),
                item(
                    "Auto", #selector(DocumentWindowController.setCardPolicyAction(_:)), "", tag: 3),
                .separator(),
                // F-STD-2: wraps the selected title text in the editor.
                item(
                    "Make Cloze", #selector(DocumentWindowController.makeClozeAction(_:)),
                    "C", modifiers: [.command, .shift]),
            ])
    }

    /// Edit ▸ Find (F-FOC-3, SPEC §6.1): NSTextFinder-style items whose
    /// actions live on the document window controller and validate
    /// against the find session (DocumentWindowController+FocusFind).
    private func findSubmenu() -> NSMenuItem {
        let submenu = NSMenu(title: "Find")
        submenu.addItem(
            item("Find…", #selector(DocumentWindowController.findAction(_:)), "f"))
        submenu.addItem(
            item(
                "Find and Replace…", #selector(DocumentWindowController.findReplaceAction(_:)),
                "f", modifiers: [.command, .option]))
        submenu.addItem(
            item("Find Next", #selector(DocumentWindowController.findNextAction(_:)), "g"))
        submenu.addItem(
            item(
                "Find Previous", #selector(DocumentWindowController.findPreviousAction(_:)),
                "G", modifiers: [.command, .shift]))
        submenu.addItem(
            item(
                "Use Selection for Find",
                #selector(DocumentWindowController.useSelectionForFindAction(_:)), "e"))
        // F-TAG-3: the filter bar (SPEC §6.1 Find: ⇧⌥⌘F).
        submenu.addItem(
            item(
                "Filter Bar",
                #selector(DocumentWindowController.filterBarAction(_:)),
                "F", modifiers: [.command, .option, .shift]))
        let menuItem = NSMenuItem()
        menuItem.title = "Find"
        menuItem.submenu = submenu
        return menuItem
    }

    private func appMenuItem() -> NSMenuItem {
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let appName = AppIdentity.appName
        appMenu.addItem(
            withTitle: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "")
        // SPEC §13 in-app updates (ADR-0021): the wiring lives in
        // AppDelegate+Updater so this type stays under
        // swiftlint's type_body_length.
        addUpdaterItems(to: appMenu)
        // F-SET (SPEC §5.20): the Settings window, ⌘,.
        appMenu.addItem(
            withTitle: "Settings…", action: #selector(AppDelegate.settingsAction(_:)),
            keyEquivalent: ",")
        appMenu.addItem(.separator())
        let services = NSMenuItem()
        services.title = "Services"
        services.submenu = NSMenu(title: "Services")
        // AppKit fills the menu it is told about (F-INT-6).
        NSApp.servicesMenu = services.submenu
        appMenu.addItem(services)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(
            withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "H")
        appMenu.addItem(
            withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.title = appName
        appMenuItem.submenu = appMenu
        return appMenuItem
    }

    func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menuItem = NSMenuItem()
        let submenu = NSMenu(title: title)
        for entry in items {
            submenu.addItem(entry)
        }
        menuItem.title = title
        menuItem.submenu = submenu
        return menuItem
    }

    func item(
        _ title: String, _ action: Selector, _ key: String,
        modifiers: NSEvent.ModifierFlags = [.command], hidden: Bool = false, tag: Int = 0
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.target = nil
        menuItem.keyEquivalentModifierMask = modifiers
        menuItem.isHidden = hidden
        menuItem.tag = tag
        return menuItem
    }
}
