import AppKit

/// F-TSK-3: the due/overdue chips are only as fresh as their scene
/// build. Scenes rebuild on model changes, so a map left open across
/// midnight — or a manually changed clock, or a wake from sleep — would
/// otherwise keep yesterday's "Today" and miss newly overdue tasks.
/// These three notifications cover those cases and force the same full
/// rebuild a model change takes, against the injected `currentDate`.
@MainActor
extension DocumentWindowController {
    /// Registers the day-boundary observers. Selector-based so AppKit's
    /// own unregistration on deallocation applies; called once from
    /// `init`.
    func observeDayBoundaryChanges() {
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(dayBoundaryDidChange),
            name: .NSCalendarDayChanged, object: nil)
        center.addObserver(
            self, selector: #selector(dayBoundaryDidChange),
            name: .NSSystemClockDidChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(dayBoundaryDidChange),
            name: NSWorkspace.didWakeNotification, object: nil)
    }

    /// A new calendar day, a clock change, or a wake: rebuild the whole
    /// scene so "Today"/"Tomorrow"/"Yesterday" and the red overdue chip
    /// agree with the clock again. A full build (not the incremental
    /// path) is deliberate — no command dirties the nodes whose labels
    /// change.
    ///
    /// Not isolated: the system posts the day and clock changes on a
    /// background thread, where a main-actor method would trap.
    @objc nonisolated private func dayBoundaryDidChange(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, canvas.scene != nil else { return }
            updateScene(preserveCamera: true)
        }
    }
}
