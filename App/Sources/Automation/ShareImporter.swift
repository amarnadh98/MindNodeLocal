import AppKit
import Foundation
import MapAutomation
import MapCore

/// Applies one Share extension payload through the app's normal document
/// paths (SPEC §5.16 F-INT-6, ADR-0044). The extension never touches a
/// document: a "New map" share becomes a fresh untitled document through
/// the same import path as `x-arbor://new`; an "Inbox map" share appends
/// under the Inbox node as ONE grouped `MapCommand` on an open document
/// (one undo step) or ONE atomic write on a closed one — the exact
/// contract of "Add Selection to Arbor Inbox".
@MainActor
enum ShareImporter {
    enum ImportError: Error, CustomStringConvertible, Equatable {
        case cannotCreateDocument
        case imageNotStored

        var description: String {
            switch self {
            case .cannotCreateDocument: "Arbor could not create a document for the share."
            case .imageNotStored: "Arbor could not store the shared image."
            }
        }
    }

    enum Outcome: Equatable {
        case openedNewMap
        case appendedToInbox
        /// The user picked the Inbox but none is configured: the capture
        /// was kept as a new map instead (never silently dropped), and the
        /// caller explains where to set one.
        case openedNewMapBecauseNoInbox
    }

    /// Applies `stored`, returning what happened so the router can give
    /// feedback. Throws only when the capture could not be kept at all.
    @discardableResult
    static func apply(_ stored: StoredShare) throws -> Outcome {
        // Content-addressed exactly like MediaCoordinator's insert path,
        // so the command names the bytes before either path stores them.
        let asset = stored.imageData.map { ArborPackage.assetFilename($0, ext: "png") }

        switch stored.payload.destination {
        case .newMap:
            try openNewMap(stored, asset: asset)
            return .openedNewMap
        case .inbox:
            guard let url = AutomationSettings.inboxURL() else {
                try openNewMap(stored, asset: asset)
                return .openedNewMapBecauseNoInbox
            }
            try appendToInbox(stored, asset: asset, at: url)
            return .appendedToInbox
        }
    }

    /// A fresh untitled document seeded from the share — no command on a
    /// pristine placeholder, like every import path (SPEC §5.17).
    private static func openNewMap(_ stored: StoredShare, asset: String?) throws {
        guard
            let document = try NSDocumentController.shared.makeUntitledDocument(
                ofType: AppIdentity.documentUTI
            ) as? MapDocument
        else {
            throw ImportError.cannotCreateDocument
        }
        do {
            if let data = stored.imageData {
                guard document.addAsset(data, ext: "png") == asset else {
                    throw ImportError.imageNotStored
                }
            }
            let model = try ShareCapture.newMapModel(
                for: stored.payload, in: document.model, asset: asset)
            document.store.replaceModel(model)
            document.updateChangeCount(.changeDone)
            NSDocumentController.shared.addDocument(document)
            document.makeWindowControllers()
            document.showWindows()
        } catch {
            // Nothing was added: release the scratch document rather than
            // leaving a pristine untitled window behind.
            document.close()
            throw error
        }
    }

    /// Appends under the inbox's Inbox node: one grouped command through
    /// an open document's store, or one atomic headless write.
    private static func appendToInbox(
        _ stored: StoredShare, asset: String?, at url: URL
    ) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }

        if let open = AppMapDirectory.openDocument(matching: url.path) {
            if let data = stored.imageData {
                guard open.addAsset(data, ext: "png") == asset else {
                    throw ImportError.imageNotStored
                }
            }
            let command = try ShareCapture.inboxCommand(
                for: stored.payload, in: open.model, asset: asset)
            try open.store.perform(command)
            open.updateChangeCount(.changeDone)
            open.showWindows()
            return
        }

        // Closed: coordinated read → one grouped command → atomic write,
        // with the image bytes in the same coordination.
        let contents = try HeadlessMapEditor.read(at: url)
        let command = try ShareCapture.inboxCommand(
            for: stored.payload, in: contents.model, asset: asset)
        let assets = stored.imageData.map { [HeadlessMapEditor.PendingAsset(data: $0, ext: "png")] } ?? []
        try HeadlessMapEditor.apply([command], at: url, author: .user, assets: assets)
        // Show where it landed — a share into a closed inbox otherwise
        // finishes with no visible result.
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
    }
}
