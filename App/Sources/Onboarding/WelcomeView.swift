import AppKit
import SwiftUI

/// F-ONB-1: the first-launch welcome. Four cards — Think · Draw ·
/// Present · Learn, the app's purpose (SPEC §1) — then "Open Sample
/// Map" (the tour map that teaches by doing), "New Map" or "New
/// Diagram". The seen
/// flag persists in UserDefaults; Help ▸ "Welcome to Arbor" reopens
/// the window regardless, and closing it counts as seen (a dismissed
/// welcome never nags).
@MainActor
final class WelcomeCoordinator: NSObject, NSWindowDelegate {
    static let seenKey = "OnboardingWelcomeSeen"

    private var window: NSWindow?

    /// Showing now, or about to at this launch. AppKit asks whether to
    /// open an untitled map before the welcome is on screen, so the seen
    /// flag decides, not just the window.
    var isShowingOrPending: Bool {
        window?.isVisible == true || !UserDefaults.standard.bool(forKey: Self.seenKey)
    }

    /// Shows the welcome once per user (`force` is Help's reopen).
    func showIfNeeded(force: Bool = false) {
        guard force || !UserDefaults.standard.bool(forKey: Self.seenKey) else { return }
        show()
    }

    func show() {
        guard window == nil else {
            window?.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 440),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false)
        window.title = "Welcome to Arbor"
        window.isRestorable = false
        // Programmatic windows default to released-when-closed; the
        // coordinator owns the window (and hosted tests close it), so
        // its lifetime must follow the reference, not the close event.
        window.isReleasedWhenClosed = false
        window.center()
        let coordinator = WelcomeActions(
            openSampleMap: { [weak self] in self?.openSampleMap() },
            newMap: { [weak self] in self?.newMap() },
            newDiagram: { [weak self] in self?.newDiagram() })
        let face = NSHostingView(rootView: WelcomeView(actions: coordinator))
        // The window's size is fixed; the cards must not stretch it.
        face.sizingOptions = []
        window.contentView = face
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    /// "Open Sample Map": the tour is written fresh and opened as a
    /// real document the user can keep, restyle or throw away.
    private func openSampleMap() {
        markSeenAndClose()
        SampleMap.openTour()
    }

    /// "New Map": the standard untitled document (which starts in the
    /// Settings default theme with its root already editing, F-CAN-3).
    private func newMap() {
        markSeenAndClose()
        NSDocumentController.shared.newDocument(nil)
    }

    /// "New Diagram": the same blank canvas as File ▸ New Diagram.
    private func newDiagram() {
        markSeenAndClose()
        NSApp.sendAction(#selector(AppDelegate.newDiagramAction(_:)), to: NSApp.delegate, from: nil)
    }

    /// For hosted tests: the open welcome window, if any.
    var windowForTesting: NSWindow? { window }

    /// For hosted tests: the "New Map" door's coordinator path (the
    /// hosted button calls the same closure).
    func chooseNewMapForTesting() {
        newMap()
    }

    private func markSeenAndClose() {
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        window?.close()
    }

    // MARK: NSWindowDelegate

    /// Any dismissal (the close button included) marks the welcome
    /// seen — the first-run path happens exactly once per user. The
    /// class is MainActor, AppKit's delegate methods hop here on the
    /// main thread like every other NSWindowDelegate in this app.
    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        if let closing = notification.object as? NSWindow, closing === window {
            window = nil
        }
    }
}

/// The welcome's action surface (the SlidesUIActions pattern).
struct WelcomeActions: Sendable {
    var openSampleMap: @MainActor () -> Void = {}
    var newMap: @MainActor () -> Void = {}
    var newDiagram: @MainActor () -> Void = {}
}

/// The welcome face: the four cards plus the three doors.
struct WelcomeView: View {
    let actions: WelcomeActions

    private struct Card {
        let title: String
        let symbol: String
        let text: String
    }

    private let cards: [Card] = [
        Card(
            title: "Think", symbol: "lightbulb.max",
            text: "Type one idea, press ⇥, type the next. The map grows as fast as you think."),
        Card(
            title: "Draw", symbol: "scribble.variable",
            text: "Sketch an architecture by hand. Arrows stay attached when you move things."),
        Card(
            title: "Present", symbol: "play.circle",
            text: "Turn any map into a talk. Branches build on screen, one key press at a time."),
        Card(
            title: "Learn", symbol: "graduationcap",
            text: "Mark a branch and study it. The map remembers what you forgot, and when."),
    ]

    var body: some View {
        VStack(spacing: 24) {
            Text("Welcome to Arbor")
                .font(.system(size: 26, weight: .bold))
            Text("One canvas for mind maps and hand-drawn diagrams. Your files stay on this Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 16) {
                ForEach(cards, id: \.title) { card in
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: card.symbol)
                            .font(.system(size: 30))
                            .frame(height: 40)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                        Text(card.title)
                            .font(.title3.weight(.semibold))
                        Text(card.text)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(
                        Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(card.title). \(card.text)")
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Button("Open Sample Map", action: actions.openSampleMap)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Button("New Map", action: actions.newMap)
                    .controlSize(.large)
                Button("New Diagram", action: actions.newDiagram)
                    .controlSize(.large)
            }
            Text("The sample map is a tour — every branch tells you which key to press next.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
