import AppKit
import CanvasKit

// Menu-item validation for the toolbar's own document window: split out
// of DocumentWindowController+Toolbar.swift so neither file carries the
// whole chrome story. The per-area helpers return nil for an action they
// do not own; the first owner decides, exactly as one switch did before.

extension DocumentWindowController {
    // MARK: validation (by selection — §14.1)

    /// The first selected node with children, and whether it is folded —
    /// the Fold item's target state. Nil while editing (the keys belong
    /// to the overlay then) or with no foldable selection.
    private func foldSelectionState() -> (id: String, folded: Bool)? {
        guard !canvas.isEditing, let model = (document as? MapDocument)?.store.model else {
            return nil
        }
        for id in canvas.selection.sorted() {
            guard let node = model.nodes[id], !node.children.isEmpty else { continue }
            return (id, node.folded)
        }
        return nil
    }

    /// NSToolbarItemValidation: nil-target items validate through the
    /// responder chain, which lands here (the window controller).
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if let result = validateSupplementaryToolbarItem(item) {
            return result
        }
        switch item.itemIdentifier {
        case .addChild, .addSibling, .deleteSelection:
            // The actions commit-and-create (or edit text) while a node
            // is being edited, so editing keeps them live.
            return canvas.isEditing || !canvas.selection.isEmpty
        case .foldUnfold:
            if let state = foldSelectionState() {
                item.label = state.folded ? "Unfold" : "Fold"
                item.image = NSImage(
                    systemSymbolName: state.folded ? "chevron.right.circle" : "chevron.down.circle",
                    accessibilityDescription: item.label)
            } else {
                item.label = "Fold/Unfold"
            }
            return canvas.isEditing || foldSelectionState() != nil
        default:
            // Zoom and minimap work with nothing selected.
            return true
        }
    }

    /// NSMenuItemValidation: the View ▸ Minimap checkmark, the zoom
    /// menu's step marks, the AI menu's availability (F-AI-1) and the
    /// per-document cloud flag's state (SPEC §12); editing actions
    /// disable with no selection. Read-only documents (F-DOC-4) deny
    /// every mutating action first, and the F-DOC safety items validate
    /// through their own helper in the default chain.
    ///
    /// Split into per-area validators (each returns nil for an action it
    /// does not own) so no single function trips swiftlint's complexity
    /// limit; the first owner still decides, exactly as the one switch
    /// did before.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let readOnly = validateReadOnlyMenuItem(menuItem) {
            return readOnly
        }
        for validate in menuItemValidators {
            if let result = validate(menuItem) {
                return result
            }
        }
        return validateFallbackMenuItem(menuItem)
    }

    /// The per-area validators, in the order the old switch tested its
    /// cases. Each one answers only for its own actions.
    private var menuItemValidators: [(NSMenuItem) -> Bool?] {
        [
            { self.validateViewStateMenuItem($0) },
            { self.validatePresentationStateMenuItem($0) },
            { self.validateAIStateMenuItem($0) },
            { self.validateEditingStateMenuItem($0) },
            { self.validateContentSelectionMenuItem($0) },
            { self.validateTaskContentMenuItem($0) },
            { self.validateStudyStateMenuItem($0) },
            { self.validateRecallStateMenuItem($0) },
        ]
    }

    // MARK: validation — view state

    private func validateViewStateMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(toggleMinimapAction(_:)):
            menuItem.state =
                ((UserDefaults.standard.object(forKey: Self.minimapDefaultsKey) as? Bool) ?? true)
                ? .on : .off
            return true
        case #selector(toggleStatusBarAction(_:)):
            menuItem.state = DocumentPreferences.statusBarVisible ? .on : .off
            return true
        case #selector(showTagPillsAction(_:)):
            menuItem.state =
                ((UserDefaults.standard.object(forKey: Self.showsTagPillsDefaultsKey) as? Bool) ?? true)
                ? .on : .off
            return true
        case #selector(toggleOutlineOptionAction(_:)):
            guard let option = OutlinePreferences.Option(rawValue: menuItem.tag) else { return false }
            menuItem.state = OutlinePreferences.isOn(option) ? .on : .off
            return true
        case #selector(highlightTasksAction(_:)):
            menuItem.state = canvas.highlight == .tasks ? .on : .off
            return true
        default:
            return nil
        }
    }

    // MARK: validation — zoom and presentation

    private func validatePresentationStateMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(zoomStepAction(_:)):
            menuItem.state =
                menuItem.tag == Self.zoomPercent(of: canvas.camera.scale) ? .on : .off
            return true
        case #selector(resumePresentationAction(_:)):
            // ⌘⏎ (F-PRE-6) only means "resume" while a run is paused
            // into live edit; otherwise ⌘⏎ keeps its editing meaning.
            return presentationCoordinatorBox?.isLiveEditPaused == true
        case #selector(toggleSlidesSidebarAction(_:)):
            menuItem.state = slidesSidebarBox?.isVisible == true ? .on : .off
            return true
        default:
            return nil
        }
    }

    // MARK: validation — AI

    private func validateAIStateMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(aiExpandAction(_:)), #selector(generateMapAction(_:)),
            #selector(aiSummarizeBranchAction(_:)), #selector(aiRewriteTitlesAction(_:)),
            #selector(aiSuggestTitleAction(_:)):
            // F-AI-1: with AI off entirely the items hide, not just
            // disable — see AIController.menuAvailable and the AI
            // menu's delegate in AppDelegate.
            menuItem.isHidden = !ai.menuAvailable
            return ai.menuAvailable
        case #selector(aiToggleNeverSendToCloudAction(_:)):
            menuItem.state = ai.neverSendToCloud ? .on : .off
            return true
        default:
            return nil
        }
    }

    // MARK: validation — editing

    private func validateEditingStateMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(deleteNodeOnlyAction(_:)), #selector(addChildAction(_:)),
            #selector(addSiblingBelow(_:)), #selector(addSiblingAboveAction(_:)),
            #selector(insertParentAction(_:)):
            return canvas.isEditing || !canvas.selection.isEmpty
        case #selector(toggleFoldAction(_:)):
            return canvas.isEditing || foldSelectionState() != nil
        default:
            return nil
        }
    }

    // MARK: validation — content

    /// M3 content: the note/link/tag actions need a selected node
    /// (and no editing session — the keys belong to the overlay).
    private func validateContentSelectionMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(noteAction(_:)), #selector(linkAction(_:)),
            #selector(tagsAction(_:)), #selector(tagHighlightAction(_:)),
            #selector(toggleTaskAction(_:)), #selector(showLinkedFromAction(_:)):
            return !canvas.isEditing && !canvas.selection.isEmpty
        default:
            return nil
        }
    }

    /// Tasks and links validate on the selection's content, not just its
    /// shape: Complete/Task Details need a task, Open Link a link.
    private func validateTaskContentMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(completeTaskAction(_:)), #selector(taskDetailsAction(_:)):
            return !canvas.isEditing && selectionHasTask
        case #selector(openLinkAction(_:)):
            return !canvas.isEditing && selectionHasLink
        default:
            return nil
        }
    }

    private var selectionHasTask: Bool {
        canvas.selection.contains { id in
            contentStore?.model.nodes[id]?.task != nil
        }
    }

    private var selectionHasLink: Bool {
        canvas.selection.contains { id in
            contentStore?.model.nodes[id]?.link != nil
        }
    }

    // MARK: validation — study

    /// F-STD: the study menu's own validation (checkmark states,
    /// editing-sensitive enabling) lives with the actions.
    private func validateStudyStateMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        guard let action = menuItem.action, Self.studyMenuSelectors.contains(action) else {
            return nil
        }
        return validateStudyMenuItem(menuItem)
    }

    /// Every Study-menu action that `validateStudyMenuItem` owns.
    private static let studyMenuSelectors: Set<Selector> = [
        #selector(makeStudyDeckAction(_:)),
        #selector(setCardPolicyAction(_:)),
        #selector(makeClozeAction(_:)),
        #selector(studyBranchAction(_:)),
        #selector(studyDocumentAction(_:)),
        #selector(studyDueAction(_:)),
        #selector(studyWeakestBranchAction(_:)),
        #selector(toggleMasteryOverlayAction(_:)),
        #selector(showStudyDashboardAction(_:)),
    ]

    /// F-STD-5: recall's own validation (active-state checkmark, needs a
    /// branch with descendants).
    private func validateRecallStateMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        guard menuItem.action == #selector(recallAction(_:)) else { return nil }
        return validateRecallMenuItem(menuItem)
    }

    // MARK: validation — per-surface helpers

    /// Everything no earlier validator owns: relations, find/filter,
    /// themes, media, inspector, structure, notes, printing and the
    /// document-safety items, each validating through its own helper.
    private func validateFallbackMenuItem(_ menuItem: NSMenuItem) -> Bool {
        validateStyleClipboardMenuItem(menuItem) ?? validateDrawingMenuItem(menuItem) ?? validateRelationMenuItem(
            menuItem)
            ?? validateFocusFindMenuItem(menuItem)
            ?? validateThemesMenuItem(menuItem) ?? validateMediaMenuItem(menuItem)
            ?? validateInspectorMenuItem(menuItem) ?? validateStructureMenuItem(menuItem)
            ?? validateNotesMenuItem(menuItem)
            ?? validatePrintMenuItem(menuItem) ?? validateDocumentSafetyMenuItem(menuItem)
            ?? true
    }
}
