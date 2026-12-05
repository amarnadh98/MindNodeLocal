import AppKit
import Foundation
import MapLibrary

/// The library-index seam cross-map links resolve through (F-REL-5):
/// docID → its indexed package, plus the F-LIB-3 backlink query.
/// `LibraryCoordinator` conforms at launch; hosted tests inject a fake
/// or a temp-index coordinator.
@MainActor
protocol LinkIndexProviding: AnyObject {
    func indexedEntry(docID: String) async -> LibraryEntry?
    func indexedBacklinks(docID: String, nodeID: String) async -> [Backlink]
}

/// F-REL-5's open path: an `x-arbor://open?doc=…&node=…` link in one
/// map points at a node in ANOTHER map. The docID is resolved through
/// the library index (open documents first, then the index, then the
/// recents/scan fallback `AppMapDirectory` already owns), the target
/// opens through `AutomationRouter` — the same front/select helpers the
/// URL scheme uses — and its node is selected and centred after load.
/// A link that resolves to nothing shows a non-modal "Linked map not
/// found" sheet instead of failing silently (the old deferred log).
@MainActor
final class ExternalLinkRouter {
    static let shared = ExternalLinkRouter()

    /// One resolved link target: the document's identity and package.
    struct Target: Sendable, Equatable {
        let docID: String
        let path: String
        let title: String

        var url: URL { URL(fileURLWithPath: path) }
    }

    /// The live index. Weak: `LibraryCoordinator` owns it for the app's
    /// lifetime; a test coordinator may come and go.
    weak var library: (any LinkIndexProviding)?

    /// Opening is injectable so tests capture targets instead of
    /// touching `NSDocumentController`.
    var opener: @MainActor (Target, String?) -> Void = { target, node in
        AutomationRouter.shared.openResolvedMap(
            at: target.url, docID: target.docID, node: node)
    }

    /// How a dead link reaches the user: a warning sheet on the window
    /// that carried the click, or a standalone alert when there is none.
    var presentNotFound: @MainActor (String, NSWindow?) -> Void = { reference, window in
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Linked map not found"
        alert.informativeText =
            "No map in your library matches \"\(reference)\". "
            + "The linked map may have been moved, renamed or deleted."
        alert.addButton(withTitle: "OK")
        if let window, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    /// The canvas click entry point. Resolution can hop to the index
    /// actor, so the work is detached from the click's stack.
    func open(docID: String, nodeID: String?, from window: NSWindow?) {
        Task { await performOpen(docID: docID, nodeID: nodeID, window: window) }
    }

    /// The awaitable body of `open` (hosted tests drive this directly).
    func performOpen(docID: String, nodeID: String?, window: NSWindow?) async {
        guard let target = await resolve(docID: docID) else {
            presentNotFound(docID, window)
            return
        }
        opener(target, nodeID)
    }

    /// The docID → package resolution ladder: an open document (the
    /// model's id is authoritative), then the library index, then the
    /// app directory's recents + container scan for a map the index has
    /// not seen yet.
    func resolve(docID: String) async -> Target? {
        if let open = AppMapDirectory.openDocument(matching: docID) {
            return Target(
                docID: open.model.docID, path: open.fileURL?.path ?? "",
                title: open.displayName ?? "Untitled")
        }
        if let entry = await library?.indexedEntry(docID: docID) {
            return Target(docID: entry.docID, path: entry.path, title: entry.title)
        }
        if let record = try? await AppMapDirectory().findMap(matching: docID) {
            return Target(docID: record.docID, path: record.path, title: record.title)
        }
        return nil
    }

    /// F-REL-5's "Linked From" data: every indexed link into
    /// `(docID, nodeID)`. Empty without an index (nothing to search).
    func backlinks(toDocID docID: String, nodeID: String) async -> [Backlink] {
        guard let library else { return [] }
        return await library.indexedBacklinks(docID: docID, nodeID: nodeID)
    }
}
