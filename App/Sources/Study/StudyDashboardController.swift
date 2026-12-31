import AppKit
import MapCore
import MapRender
import MapStudy
import SwiftUI
import UserNotifications

/// The study dashboard's numbers (F-STD-7), for one map or several:
/// computed before the SwiftUI view draws, which only shows them.
struct DashboardSnapshot {
    /// What the numbers cover.
    enum Scope: String, CaseIterable {
        case allMaps = "All Maps"
        case thisMap = "This Map"
    }

    let dueToday: Int
    let forecast: [Int]
    let retention: Double?
    let accuracyToday: Double?
    let streak: Int
    let heatmap: [Int]
    let totalCards: Int
    /// F-STD-7 "due per map and per deck": the Study-marked branches
    /// (F-STD-1) of one map, or the maps that have cards.
    let decks: [DeckDue]
    let scope: Scope

    static let forecastDays = 30
    static let heatmapWeeks = 26

    @MainActor static func snapshot(of document: MapDocument) -> DashboardSnapshot {
        DashboardSnapshot(of: [StudySource(document)], scope: .thisMap)
    }

    init(of sources: [StudySource], scope: Scope, now: Date = Date()) {
        var due = 0
        var total = 0
        var forecast = [Int](repeating: 0, count: Self.forecastDays)
        var remembered = 0.0
        var studied = 0
        var decks: [DeckDue] = []
        for source in sources {
            let cards = CardExtractor.extract(from: source.model)
            let states = StudyStates.states(for: cards, in: source.model)
            let dueHere = StudyStats.dueCount(cards: cards, states: states, now: now)
            due += dueHere
            total += cards.count
            let days = StudyStats.forecast(cards: cards, states: states, now: now, days: Self.forecastDays)
            forecast = zip(forecast, days).map(+)
            if let retention = StudyStats.retention(
                cards: cards, states: states, now: now,
                desiredRetention: source.model.studySettings?.retention ?? 0.9)
            {
                // Every studied card weighs the same, whichever map it is in.
                let count = cards.count { states[$0.id].map { $0.state != .new } ?? false }
                remembered += retention * Double(count)
                studied += count
            }
            switch scope {
            case .thisMap:
                decks += StudyStats.deckBreakdown(model: source.model, cards: cards, states: states, now: now)
            case .allMaps:
                if !cards.isEmpty {
                    decks.append(
                        DeckDue(id: source.model.docID, name: source.name, due: dueHere, total: cards.count))
                }
            }
        }
        let reviews = sources.flatMap(\.reviews).sorted { $0.ts < $1.ts }
        dueToday = due
        totalCards = total
        self.forecast = forecast
        retention = studied > 0 ? remembered / Double(studied) : nil
        accuracyToday = StudyStats.accuracyToday(reviews: reviews, now: now)
        streak = StudyStats.streak(reviews: reviews, now: now)
        heatmap = StudyStats.dailyReviewCounts(reviews: reviews, now: now, days: Self.heatmapWeeks * 7)
        // The most urgent map first; a map's own decks keep their order.
        self.decks = scope == .allMaps ? decks.sorted { ($0.due, $0.total) > ($1.due, $1.total) } : decks
        self.scope = scope
    }
}

/// The dashboard window: hosted SwiftUI (the study UI is one of
/// AppKit's hosted-SwiftUI surfaces per SPEC §11.1).
@MainActor
final class StudyDashboardController: NSWindowController, NSWindowDelegate {
    static let shared = StudyDashboardController()

    private var hosting: NSHostingView<StudyDashboardView>?
    private weak var map: MapDocument?
    private var loading: Task<Void, Never>?
    private var scope = DashboardSnapshot.Scope.allMaps

    private init() {
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func show(for document: MapDocument, variant: ThemeVariant) {
        map = document
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 560),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.delegate = self
            self.window = window
            refresh()
            window.center()
        } else {
            refresh()
        }
        showWindow(nil)
    }

    /// Coming back to the window shows what was studied meanwhile.
    func windowDidBecomeKey(_ notification: Notification) { refresh() }

    private func refresh() {
        loading?.cancel()
        guard scope == .allMaps else {
            if let map { render(.snapshot(of: map)) }
            return
        }
        // Open maps show at once; the ones on disk join when read.
        if hosting == nil { render(DashboardSnapshot(of: StudySource.open, scope: .allMaps)) }
        loading = Task { [weak self] in
            let sources = await StudySource.everywhere()
            guard !Task.isCancelled else { return }
            self?.render(DashboardSnapshot(of: sources, scope: .allMaps))
        }
    }

    private func render(_ snapshot: DashboardSnapshot) {
        let view = StudyDashboardView(snapshot: snapshot) { [weak self] scope in
            self?.scope = scope
            self?.refresh()
        }
        window?.title =
            snapshot.scope == .thisMap ? "Study Dashboard — \(map?.displayName ?? "Untitled")" : "Study Dashboard"
        if let hosting {
            hosting.rootView = view
        } else {
            let hosting = NSHostingView(rootView: view)
            self.hosting = hosting
            window?.contentView = hosting
        }
    }
}

/// The opt-in daily reminder (F-STD-7): a local UserNotifications
/// trigger, authorized ONLY when the user flips the toggle — the
/// permission prompt is a consequence of the opt-in, never a launch
/// side effect (SPEC §12: no un-asked-for anything). The time is the
/// dashboard's picker (9:00 default), persisted per user; nothing is
/// ever sent anywhere.
enum StudyReminder {
    static let identifier = "arbor.study.daily-reminder"

    /// Enables, disables or reschedules the reminder at the persisted
    /// time (F-STD-7 "toggle + time"); returns whether it ended up
    /// enabled (a denied permission reads as off).
    @MainActor
    static func setEnabled(_ enabled: Bool) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let time = StudyPreferences.reminderTime()
        if !enabled {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            UserDefaults.standard.set(false, forKey: StudyPreferences.dailyReminderKey)
            return false
        }
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        guard granted else {
            UserDefaults.standard.set(false, forKey: StudyPreferences.dailyReminderKey)
            return false
        }
        UserDefaults.standard.set(true, forKey: StudyPreferences.dailyReminderKey)

        // (Re)schedule at the chosen time: a time change while enabled
        // replaces the pending request atomically.
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        let content = UNMutableNotificationContent()
        content.title = "Arbor"
        content.body = "Time for today's study session."
        content.sound = .default
        var components = Calendar.current.dateComponents([.hour, .minute], from: time)
        components.second = 0
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        try? await center.add(request)
        return true
    }
}
