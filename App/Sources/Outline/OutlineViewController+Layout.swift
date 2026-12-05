import AppKit
import CanvasKit
import MapCore

/// The outline's row-height lifecycle (F-OUT-5): variable rows re-wrap
/// when the pane or the column changes width, and the first measurement
/// waits until the view has a real width instead of baking in a guess.
/// Split out of `OutlineViewController` to keep its class body under
/// the lint budget.
extension OutlineViewController {
    /// The narrowest width worth measuring at; below it the view is
    /// still being installed (first show) and heights are deferred.
    static let minimumMeasurableWidth: CGFloat = 80

    /// The width the rows are actually drawn at: the outline column
    /// (which follows the view, and the user's column drag), never the
    /// full-view bounds while a column is narrower. Nil until the view
    /// has a real width.
    var measuredContentWidth: CGFloat? {
        let viewWidth = outlineView.bounds.width
        guard viewWidth >= Self.minimumMeasurableWidth else { return nil }
        let column = outlineView.outlineTableColumn?.width ?? 0
        return column >= Self.minimumMeasurableWidth ? column : viewWidth
    }

    /// Observes the two width changes that matter: the pane resizing
    /// (a window resize or a split drag) and the user dragging the
    /// column edge. Both funnel into one throttled recalculation.
    func installWidthObservers() {
        guard !observesOutlineWidth else { return }
        observesOutlineWidth = true
        outlineView.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        for name in [
            NSView.frameDidChangeNotification, NSTableView.columnDidResizeNotification,
        ] {
            center.addObserver(
                self, selector: #selector(outlineWidthDidChange),
                name: name, object: outlineView)
        }
    }

    @objc func outlineWidthDidChange(_ notification: Notification) {
        scheduleRowHeightRecalculation()
    }

    /// Queues one height pass for this runloop turn: a live resize posts
    /// a notification per frame, and every row must be re-asked exactly
    /// once after the drag settles.
    func scheduleRowHeightRecalculation() {
        guard !isHeightRecalculationScheduled else { return }
        isHeightRecalculationScheduled = true
        Task { @MainActor [weak self] in
            self?.isHeightRecalculationScheduled = false
            self?.recalculateRowHeightsForWidthChange()
        }
    }

    /// Clears the height memo and re-asks the outline for every row's
    /// height when the measured width moved. A no-op otherwise (the
    /// scheduled pass runs after every layout).
    func recalculateRowHeightsForWidthChange() {
        guard let width = measuredContentWidth, width != lastMeasuredWidth else { return }
        lastMeasuredWidth = width
        heightCache.removeAll(keepingCapacity: true)
        guard outlineView.numberOfRows > 0 else { return }
        outlineView.noteHeightOfRows(withIndexesChanged: IndexSet(0..<outlineView.numberOfRows))
    }

    /// A decoded image thumbnail landed (F-CNT-2): reload the rows that
    /// carry an image so the thumbnail replaces the placeholder. Row
    /// heights do not change (the thumbnail is fixed-size), so the
    /// memoized heights stay valid.
    func refreshMedia() {
        guard outlineView.numberOfRows > 0, let model else { return }
        var rows = IndexSet()
        for index in 0..<outlineView.numberOfRows {
            guard let id = outlineView.item(atRow: index) as? String,
                model.nodes[id]?.image != nil
            else { continue }
            rows.insert(index)
        }
        guard !rows.isEmpty else { return }
        outlineView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
    }
}
