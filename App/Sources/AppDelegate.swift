import AppKit
import CanvasKit
import MapCore
import MapIO
import MapLibrary

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The Library window's wiring (F-LIB): index, watcher, template
    /// store and the one window. Created at launch so saves are
    /// observed from the first document on.
    private var libraryCoordinator: LibraryCoordinator?

    /// F-ONB-1: the first-launch welcome (Help ▸ Welcome to Arbor
    /// reopens it through the AppDelegate+Help extension).
    let welcomeCoordinator = WelcomeCoordinator()

    /// F-INT-6: `capture` URLs arrive before AppKit has finished restoring
    /// the user's documents. Applying one immediately would headless-write
    /// the Inbox just before a restoring `MapDocument` autosaves over it,
    /// so the gate holds them until launch and restoration are done.
    /// Hosted tests swap in a fresh gate through
    /// `beginFreshShareCaptureGateForTesting()` and restore this one after.
    private(set) var shareCaptures = AppDelegate.makeShareCaptureGate()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // SPEC §12 / ADR-0021: before anything can construct the
        // updater, register automatic checks OFF for first launch.
        AppUpdater.registerPrivacyDefaults()
        NSApp.mainMenu = buildMenu()
        libraryCoordinator = LibraryCoordinator()
        // F-QEN-1: the global hotkey and the menu-bar extra.
        QuickEntryCoordinator.shared.start()
        // F-INT-6: the Services menu responder (Info.plist NSServices).
        NSApp.servicesProvider = ServicesResponder.shared
        // F-INT-4: the local MCP socket endpoint (ADR-0030), read-only
        // by default; the helper falls back to files when it is down.
        runLaunchTasks()
        // F-ONB-1: once per user, before any document opens.
        welcomeCoordinator.showIfNeeded()
        // F-INT-6: only now may a launch-time capture be applied.
        shareCaptures.noteLaunchFinished()
    }

    func applicationWillTerminate(_ notification: Notification) {
        AutomationRuntime.stop()
    }

    /// Before AppKit's unsaved-document review: commit every open note
    /// editor's live text (F-DOC-2). The commit dirties its document, so
    /// AppKit prompts instead of quitting with a note one keystroke
    /// behind. Never test-host fatal: documents in tests are closed by
    /// the tests themselves.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for case let document as MapDocument in NSDocumentController.shared.documents {
            document.flushOpenNoteEditors()
        }
        return .terminateNow
    }

    /// Window ▸ Library (⇧⌘L, SPEC §4). AppKit calls delegate actions on
    /// the main thread; the annotation is for the compiler.
    @MainActor @objc func showLibraryAction(_ sender: Any?) {
        libraryCoordinator?.showLibrary()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    /// A launch or Dock click with no window open starts a new map (SPEC
    /// §2's golden path: "Launch → New map"), except while the welcome is
    /// up, which offers "New Map" itself.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        Self.opensUntitledMap(
            welcomeShowing: welcomeCoordinator.isShowingOrPending, isTestHost: MapDocument.isTestHost)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // The hosted test runner closes its last document window between
        // tests; quitting then would kill the run and restart the host.
        !MapDocument.isTestHost
    }
}

// MARK: - Launch

extension AppDelegate {
    /// The one delegate instance. `NSApp.delegate` is weak, so this keeps
    /// it alive.
    static let shared = AppDelegate()

    /// `@main` on an `NSApplicationDelegate` only calls
    /// `NSApplicationMain`, which creates the delegate from a main nib —
    /// and Arbor has none. Without this the delegate never existed in the
    /// running app: no menus beyond the app menu, no Library, hotkey,
    /// Services, URL handling, welcome window or MCP endpoint.
    static func main() {
        NSApplication.shared.delegate = shared
        _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
    }

    /// The one-time theme-default migration, F-INT-4 (the local MCP
    /// endpoint) and F-INT-2 (indexing each map for Spotlight as it is
    /// saved).
    func runLaunchTasks() {
        // The status bar's key moved under the `arbor.` prefix; carry a
        // stored 1.0 preference forward before any window reads it.
        AppSettings.migrateLegacyKeys()
        ThemeCatalog.migrateDefaultThemeToStudio()
        // ADR-0037: the v1 clear is one-shot and "paper" reappeared
        // after its flag was set; clear the stale default once more.
        ThemeCatalog.clearStalePaperDefault()
        AutomationRuntime.start()
        SpotlightIndexer.start()
    }

    /// The hosted test runner opens its own documents; an extra untitled
    /// window at launch would only get in their way.
    static func opensUntitledMap(welcomeShowing: Bool, isTestHost: Bool) -> Bool {
        !welcomeShowing && !isTestHost
    }

    /// F-INT-6's production gate: a capture id is applied through the
    /// router's capture path once launch and restoration are done.
    private static func makeShareCaptureGate() -> ShareLaunchGate {
        ShareLaunchGate { id in
            AutomationRouter.shared.openCapture(id: id)
        }
    }

    /// Test seam (F-INT-6): a hosted test host has already launched and
    /// activated, so its long-lived gate is permanently ready and a capture
    /// would apply immediately instead of waiting. Swapping in a fresh gate
    /// — one that has not yet seen launch or restoration — lets a test drive
    /// the queue path independently of test order. Always restore the
    /// returned gate with `restoreShareCaptureGate(_:)`.
    @discardableResult
    func beginFreshShareCaptureGateForTesting() -> ShareLaunchGate {
        let live = shareCaptures
        shareCaptures = Self.makeShareCaptureGate()
        return live
    }

    func restoreShareCaptureGate(_ gate: ShareLaunchGate) {
        shareCaptures = gate
    }
}
