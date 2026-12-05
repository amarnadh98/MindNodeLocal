import AppKit
import Foundation
import MapAutomation
import MapCore

/// The Services menu (F-INT-6): "New Arbor Map from Selection" turns the
/// selected text into a new untitled map (the same import path as the
/// `new` URL route); "Add Selection to Arbor Inbox" appends it under an
/// "Inbox" node in the configured inbox document — one undo step (open
/// document) or one atomic write (closed document), creating the Inbox
/// node if the map has none. Declared in Info.plist `NSServices`.
/// The Share extension (F-INT-6's second half) reuses the same Inbox
/// command through `ShareCapture`; its payload arrives on the
/// `x-arbor://capture` route (ADR-0044).
@MainActor
final class ServicesResponder: NSObject {
    static let shared = ServicesResponder()

    // MARK: New Arbor Map from Selection

    @objc func newMapFromSelection(
        _ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let text = pboard.string(forType: .string) else {
            error.pointee = "the selection carries no text"
            return
        }
        do {
            let document = try AutomationRouter.shared.createDocument(title: nil, outline: text)
            document.showWindows()
        } catch let failure {
            error.pointee = "Arbor could not build a map from that selection: \(failure)" as NSString
        }
    }

    // MARK: Add Selection to Arbor Inbox

    @objc func addSelectionToInbox(
        _ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let text = pboard.string(forType: .string) else {
            error.pointee = "the selection carries no text"
            return
        }
        do {
            try appendToInbox(text)
        } catch InboxError.notConfigured {
            presentError(
                "No Inbox document is configured yet. Choose one in Arbor ▸ Settings ▸ Integrations ▸ Inbox document, then use the service again."
            )
        } catch {
            presentError("Arbor could not add the selection to the inbox: \(error)")
        }
    }

    enum InboxError: Error {
        case notConfigured
        case unreadable(String)
    }

    /// Appends `text` under the inbox document's "Inbox" node — one
    /// grouped command (find-or-create the Inbox node, then insert the
    /// parsed outline under it), so one undo step on an open document and
    /// one atomic write on a closed one.
    func appendToInbox(_ text: String) throws {
        guard let url = AutomationSettings.inboxURL() else {
            throw InboxError.notConfigured
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }

        // An open instance of the inbox document edits through its store.
        if let open = AppMapDirectory.openDocument(matching: url.path) {
            try appendToInbox(text, in: open)
            return
        }
        // Closed: coordinated read → one grouped command → atomic write.
        let contents: PackageContents
        do {
            contents = try HeadlessMapEditor.read(at: url)
        } catch {
            throw InboxError.unreadable(url.lastPathComponent)
        }
        let command = try Self.inboxCommand(text: text, in: contents.model)
        try HeadlessMapEditor.apply([command], at: url, author: .user)
    }

    private func appendToInbox(_ text: String, in document: MapDocument) throws {
        let command = try Self.inboxCommand(text: text, in: document.model)
        try document.store.perform(command)
        document.updateChangeCount(.changeDone)
        document.showWindows()
    }

    /// The find-or-create + insert command, pure over the current model.
    /// The Inbox semantics live in `ShareCapture` (MapAutomation) so the
    /// Share extension's "Inbox map" destination lands identically.
    static func inboxCommand(text: String, in model: MapModel) throws -> MapCommand {
        try ShareCapture.inboxCommand(
            for: SharePayload(destination: .inbox, content: .text(text)), in: model)
    }

    private func presentError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Arbor inbox"
        alert.informativeText = message
        alert.runModal()
    }
}
