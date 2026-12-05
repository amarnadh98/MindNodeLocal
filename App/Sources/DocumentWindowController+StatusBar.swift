import AppKit
import CanvasKit
import MapCore

/// SPEC §4.1's status strip: the live zoom (click resets), node count,
/// task progress and the active filter. It is view state only — the
/// counts are cached once per model change (never per camera frame),
/// the filter label follows filter changes, and the zoom face is
/// written only when the whole percentage moves.
@MainActor
extension DocumentWindowController {
    /// ⌥⌘M's sibling: the status bar's persisted per-user preference,
    /// shared with Settings ▸ Appearance (`AppSettings.showsStatusBarKey`).
    static let statusBarDefaultsKey = AppSettings.showsStatusBarKey

    // MARK: install / visibility

    /// Creates the strip and attaches it to the current main view. Called
    /// once from `installChrome()`.
    func installStatusBar() {
        let bar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 900, height: StatusBarView.height))
        bar.onZoomReset = { [weak self] in
            self?.resetZoomFromStatusBar()
        }
        statusBar = bar
        setStatusBarVisible(DocumentPreferences.statusBarVisible)
    }

    /// View ▸ Show Status Bar: flips the persisted preference and
    /// applies it to EVERY document window — the same path Settings ▸
    /// Appearance takes, so the menu checkmark, the strip and the
    /// preference never disagree.
    @objc func toggleStatusBarAction(_ sender: Any?) {
        let updated = !DocumentPreferences.statusBarVisible
        DocumentPreferences.statusBarVisible = updated
        Self.applyStatusBarPreference(updated)
    }

    /// The one application path for the preference (View menu and
    /// Settings). Every open document window follows immediately.
    static func applyStatusBarPreference(_ visible: Bool) {
        for window in NSApp.windows {
            guard let controller = window.windowController as? DocumentWindowController else {
                continue
            }
            controller.setStatusBarVisible(visible)
            controller.documentToolbar?.validateVisibleItems()
        }
    }

    func setStatusBarVisible(_ visible: Bool) {
        guard let bar = statusBar else { return }
        bar.isHidden = !visible
        if visible {
            attachStatusBar()
            refreshStatusBar()
        }
        updateMinimapForStatusBar()
        // The find/filter bars sit above the strip; a toggle re-lays
        // them out so neither ever covers the strip or its clicks.
        relayoutBottomBars()
    }

    /// Re-parents the strip onto whichever main view is showing (map,
    /// outline, side-by-side). With a trailing split installed the view
    /// lives inside the split's main item, so this keeps working.
    /// Re-parenting happens only when the host view actually changes;
    /// the floating bars are docked above the strip's footprint, so the
    /// strip can never cover an open find or filter bar.
    func attachStatusBar() {
        guard let bar = statusBar, !bar.isHidden else { return }
        bar.attach(to: statusBarHost)
    }

    /// The main view the strip rides under: the canvas in Map and (its
    /// map pane) in Side-by-side, the outline pane in Outline. Attaching
    /// directly to the split would add a third pane, so Side-by-side
    /// rides under the canvas instead.
    var statusBarHost: NSView {
        switch activeViewMode {
        case .map, .sideBySide: canvas
        case .outline: outlineController.view
        }
    }

    /// The strip's footprint at the bottom of the visible main view
    /// (0 while hidden). The find and filter bars subtract this so they
    /// always sit above it.
    var statusBarBottomInset: CGFloat {
        guard let bar = statusBar, !bar.isHidden else { return 0 }
        return StatusBarView.height
    }

    /// Re-lays the floating bottom bars after the strip appears,
    /// disappears or changes host.
    func relayoutBottomBars() {
        focusFind.layoutForChromeChange()
        mediaCoordinator.layoutForChromeChange()
    }

    /// The minimap keeps its bottom-right corner clear of the strip's
    /// 22 pt (only while both share the canvas).
    private func updateMinimapForStatusBar() {
        guard let minimap, minimap.superview === canvas else { return }
        let inset = (statusBar?.isHidden == false) ? StatusBarView.height : 0
        var frame = minimap.frame
        frame.origin.y = canvas.bounds.maxY - frame.height - MinimapView.canvasMargin - inset
        minimap.frame = frame
    }

    // MARK: live values

    /// A model change or a filter change: one walk of the node map, no
    /// more. Counts are stored in the view, not recomputed on camera
    /// frames (a pan at 100% never touches this path).
    func refreshStatusBar() {
        guard let bar = statusBar, !bar.isHidden else { return }
        bar.update(makeStatusBarSnapshot())
    }

    func makeStatusBarSnapshot() -> StatusBarSnapshot {
        guard let model = store?.model else { return .empty }
        var tasksDone = 0
        var tasksTotal = 0
        for node in model.nodes.values {
            guard let task = node.task else { continue }
            tasksTotal += 1
            if task.done { tasksDone += 1 }
        }
        return StatusBarSnapshot(
            zoomPercent: Self.zoomPercent(of: canvas.camera.scale),
            nodeCount: model.nodes.count,
            tasksDone: tasksDone,
            tasksTotal: tasksTotal,
            filterSummary: statusBarFilterSummary(in: model))
    }

    /// "filter: #exam · open tasks · due today" — ids resolved to tag
    /// names so the strip never shows a UUID.
    func statusBarFilterSummary(in model: MapModel) -> String? {
        guard let filter = mediaCoordinator.filter, !filter.isEmpty else { return nil }
        var parts: [String] = []
        if !filter.tagIDs.isEmpty {
            let names = filter.tagIDs.compactMap { id in
                model.tags?.first { $0.id == id }?.name
            }.sorted()
            if !names.isEmpty {
                parts.append(names.map { "#\($0)" }.joined(separator: " "))
            }
        }
        if let state = filter.taskState {
            parts.append(Self.filterTaskLabel(state))
        }
        if let note = filter.hasNote {
            parts.append(note ? "has note" : "no note")
        }
        if let image = filter.hasImage {
            parts.append(image ? "has image" : "no image")
        }
        if let attachment = filter.hasAttachment {
            parts.append(attachment ? "has attachment" : "no attachment")
        }
        if let type = filter.nodeType, !type.isEmpty {
            parts.append("type \(type)")
        }
        if let mastery = filter.mastery {
            parts.append("\(mastery.rawValue) mastery")
        }
        if let due = filter.due {
            parts.append(Self.filterDueLabel(due))
        }
        if let text = filter.text?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
            parts.append("\"\(text)\"")
        }
        guard !parts.isEmpty else { return nil }
        return "filter: " + parts.joined(separator: " ")
    }

    private static func filterTaskLabel(_ state: NodeFilter.TaskState) -> String {
        switch state {
        case .task: "tasks"
        case .open: "open tasks"
        case .done: "done tasks"
        case .notask: "non-tasks"
        }
    }

    private static func filterDueLabel(_ due: NodeFilter.Due) -> String {
        switch due {
        case .any: "has due date"
        case .overdue: "overdue"
        case .today: "due today"
        case .week: "due this week"
        }
    }

    // MARK: zoom click

    /// The status bar's zoom face: 100% first, then fit (the two
    /// destinations the toolbar's pull-down offers). Via the canvas's
    /// existing zoom path, so the camera animation and the toolbar's %
    /// stay in sync.
    func resetZoomFromStatusBar() {
        if Self.zoomPercent(of: canvas.camera.scale) != 100 {
            canvas.zoomToScale(1)
        } else {
            canvas.zoomToFit()
        }
    }
}
