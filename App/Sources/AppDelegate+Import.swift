import AppKit
import Foundation
import MapAutomation
import UniformTypeIdentifiers

/// F-INT-6: holds `capture` URLs that arrive before launch and document
/// restoration have finished (ADR-0044). A capture applied too early
/// headless-writes the Inbox while AppKit is still restoring the user's
/// windows; the restoring `MapDocument` then autosaves its older model
/// over the freshly written share. Queuing until restoration completes
/// keeps the capture and lets `ShareImporter` see the real open document.
@MainActor
final class ShareCaptureQueue {
    /// Captures waiting for launch/restoration, in arrival order.
    private(set) var pending: [String] = []
    /// True once launch and restoration are done and captures apply
    /// immediately.
    private(set) var isReady = false

    private let apply: @MainActor (String) -> Void

    init(apply: @escaping @MainActor (String) -> Void) {
        self.apply = apply
    }

    /// Queues a capture id, or applies it now when the app is ready.
    func receive(id: String) {
        guard isReady else {
            pending.append(id)
            return
        }
        apply(id)
    }

    /// Launch and restoration are done: apply everything queued, in order,
    /// and switch to immediate handling.
    func markReady() {
        guard !isReady else { return }
        isReady = true
        let queued = pending
        pending.removeAll()
        for id in queued {
            apply(id)
        }
    }
}

/// The launch half of F-INT-6's capture queue: a capture may not touch a
/// document until the app has finished launching *and* AppKit has finished
/// restoring the user's windows. Restoration completes before the app
/// first becomes active, so that activation is the signal; an app that is
/// already active when launch finishes flushes immediately.
@MainActor
final class ShareLaunchGate {
    let queue: ShareCaptureQueue
    private var launchFinished = false
    private var restorationFinished = false
    private var activationObserver: NSObjectProtocol?
    /// Production reads `NSApp.isActive`; injected so tests can drive the
    /// "launch finished while already active" branch deterministically.
    private let isAppActive: @MainActor () -> Bool

    init(
        isAppActive: @escaping @MainActor () -> Bool = { NSApp.isActive },
        apply: @escaping @MainActor (String) -> Void
    ) {
        self.isAppActive = isAppActive
        queue = ShareCaptureQueue(apply: apply)
    }

    /// Queues a capture id until the gate opens (see `ShareCaptureQueue`).
    func receive(id: String) {
        queue.receive(id: id)
    }

    /// Called at the end of `applicationDidFinishLaunching`.
    func noteLaunchFinished() {
        launchFinished = true
        if isAppActive() {
            markRestorationFinished()
        } else if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.markRestorationFinished()
                }
            }
        }
        flushIfReady()
    }

    /// AppKit finished restoring the user's windows. Production observes
    /// this through app activation; tests call it directly.
    func markRestorationFinished() {
        restorationFinished = true
        flushIfReady()
    }

    private func flushIfReady() {
        guard launchFinished, restorationFinished else { return }
        queue.markReady()
    }
}

/// Dock drops, Finder double-clicks of foreign formats and File ▸ Import…
/// (F-IO, F-INT-5). Kept in an extension so the AppDelegate class body
/// stays under swiftlint's `type_body_length` limit.
extension AppDelegate {
    /// Dock drops and Finder double-clicks of foreign formats
    /// (`.opml`, `.md`, `.txt`, `.mm`, `.xmind`, `.mindnode`): each opens
    /// as a NEW untitled Arbor document (never overwriting the source);
    /// an importer failure becomes a sheet on the key window with the
    /// importer's own message. Declared as handled here so AppKit's
    /// default document-controller routing (which would hand the file to
    /// `MapDocument.read` without the untitling bookkeeping below) is
    /// replaced by the explicit import path. F-INT-5: `x-arbor://` links
    /// (open/new/add/study) route to automation; malformed links surface
    /// a readable alert, never a crash. F-INT-6: a `capture` link waits
    /// for launch and restoration to finish before it touches a document.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if !url.isFileURL {
                if case .capture(let id)? = try? ArborURL.parse(url) {
                    shareCaptures.receive(id: id)
                } else {
                    AutomationRouter.shared.open(url)
                }
                continue
            }
            // F-STY-5: .arbortheme files install into the themes
            // folder instead of opening as documents.
            if url.pathExtension.lowercased() == ThemeCatalog.themeFileExtension {
                installTheme(at: url)
                continue
            }
            do {
                _ = try DocumentImporter.openForeignDocument(at: url)
            } catch {
                DocumentImporter.presentImportError(error, for: NSApp.keyWindow)
            }
        }
    }

    /// File ▸ Import… (F-IO): pick foreign files, open each as a new
    /// untitled Arbor document.
    @objc func importAction(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = DocumentImporter.importableFormats.compactMap { format in
            UTType(format.utTypeIdentifier)
        }
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        for url in panel.urls {
            do {
                _ = try DocumentImporter.openForeignDocument(at: url)
            } catch {
                DocumentImporter.presentImportError(error, for: panel.sheetParent ?? NSApp.keyWindow)
            }
        }
    }
}
