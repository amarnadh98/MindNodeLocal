import AppKit
import Foundation
import MapAutomation
import MapCore
import Testing

@testable import Arbor

/// F-INT-6's Share half end to end: a payload put on the transfer
/// pasteboard reaches the app through `x-arbor://capture`, becomes a new
/// map or a one-step Inbox append, and never mutates a document from the
/// extension (ADR-0044).
@Suite(.serialized)
@MainActor
struct ShareExtensionTests {
    /// Puts one share on the same transfer channel the extension uses.
    private func stage(_ payload: SharePayload, imageData: Data? = nil) throws -> StoredShare {
        let stored = StoredShare(payload: payload, imageData: imageData)
        let channel = SharePasteboard.pasteboard
        channel.clearContents()
        let data = try ShareTransfer.encode(stored)
        #expect(
            channel.setData(
                data, forType: NSPasteboard.PasteboardType(ShareTransfer.payloadType)))
        return stored
    }

    private func untitledDocuments(named title: String) -> [MapDocument] {
        (NSDocumentController.shared.documents as? [MapDocument] ?? []).filter {
            $0.fileURL == nil && $0.model.title == title
        }
    }

    /// Closes a scratch document without putting a save panel in the test
    /// host's face (the capture marks new maps edited on purpose).
    private func closeWithoutPrompt(_ document: MapDocument) {
        document.updateChangeCount(.changeCleared)
        document.close()
    }

    private func temporaryPackage(_ model: MapModel) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-\(UUID().uuidString).arbor")
        try ArborPackage.write(
            model, meta: PackageMeta(docID: model.docID), to: url)
        return url
    }

    @Test func captureRouteOpensANewMapFromSharedText() throws {
        let stored = try stage(
            SharePayload(
                destination: .newMap, title: "Web clip", content: .text("Idea\n\tDetail")))
        try AutomationRouter.shared.apply(.capture(id: stored.id))

        let created = try #require(untitledDocuments(named: "Web clip").last)
        defer { closeWithoutPrompt(created) }
        let root = try #require(created.model.roots.first)
        #expect(created.model.nodes[root]?.title.text == "Idea")
        #expect(created.model.nodes[root]?.children.count == 1)
        #expect(MapValidator.validate(created.model).isEmpty)
    }

    @Test func captureRouteStoresTheImageInTheNewDocument() throws {
        let png = Data("shared-png-bytes".utf8)
        let stored = try stage(
            SharePayload(
                destination: .newMap, title: "Diagram",
                content: .image(pixelSize: [400, 200])),
            imageData: png)
        try AutomationRouter.shared.apply(.capture(id: stored.id))

        let created = try #require(untitledDocuments(named: "Diagram").last)
        defer { closeWithoutPrompt(created) }
        let asset = ArborPackage.assetFilename(png, ext: "png")
        let root = try #require(created.model.roots.first)
        #expect(created.model.nodes[root]?.image?.asset == asset)
        #expect(created.model.nodes[root]?.image?.size == [320, 160])
        #expect(created.assetData(asset) == png)
    }

    @Test func captureRouteAppendsToTheOpenInboxAsOneUndoStep() throws {
        var inboxModel = MapModel.emptyDocument(docID: "share-inbox")
        inboxModel.roots = ["inbox"]
        inboxModel.nodes["inbox"] = Node(id: "inbox", title: NodeTitle(text: "Inbox"))
        let url = try temporaryPackage(inboxModel)
        AutomationSettings.setInbox(url: url)
        defer {
            AutomationSettings.clearInbox()
            try? FileManager.default.removeItem(at: url)
        }
        let document = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: url, ofType: AppIdentity.documentUTI) as? MapDocument)
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        defer {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        document.store.undoManager.removeAllActions()

        let stored = try stage(
            SharePayload(
                destination: .inbox, title: "Read later",
                content: .url("https://example.com/post")))
        try AutomationRouter.shared.apply(.capture(id: stored.id))

        let children = document.model.nodes["inbox"]?.children ?? []
        #expect(children.count == 1)
        let item = document.model.nodes[children[0]]
        #expect(item?.title.text == "Read later")
        #expect(item?.link == "https://example.com/post")

        // ONE undo step removes the whole capture again.
        document.store.undoManager.undo()
        #expect(document.model.nodes["inbox"]?.children.isEmpty == true)
        #expect(document.store.undoManager.canUndo == false)
    }

    /// An "Inbox map" share with no inbox configured is kept, not
    /// dropped: it opens as a new map and the app says where to fix it.
    @Test func captureWithoutAnInboxFallsBackToANewMapWithAnExplanation() throws {
        AutomationSettings.clearInbox()
        let original = AutomationRouter.shared.alertPresenter
        var shown: [String] = []
        AutomationRouter.shared.alertPresenter = { shown.append($0) }
        defer { AutomationRouter.shared.alertPresenter = original }

        let stored = try stage(
            SharePayload(
                destination: .inbox, title: "Kept share", content: .text("Do not lose me")))
        try AutomationRouter.shared.apply(.capture(id: stored.id))

        let created = try #require(untitledDocuments(named: "Kept share").last)
        defer { closeWithoutPrompt(created) }
        #expect(created.model.nodes[created.model.roots[0]]?.title.text == "Do not lose me")
        #expect(shown.count == 1)
        #expect(shown[0].contains("No Inbox document"))
    }

    @Test func captureWithoutAPendingShareReportsIt() throws {
        SharePasteboard.pasteboard.clearContents()
        #expect(throws: SharePasteboard.ReadError.noPendingShare) {
            try AutomationRouter.shared.apply(.capture(id: "nothing-pending"))
        }
    }

    /// The channel is one-shot: taking a payload clears it, so a stale
    /// capture can never replay after the app already imported it.
    @Test func takingAPayloadConsumesTheChannel() throws {
        let stored = try stage(
            SharePayload(destination: .newMap, content: .text("once")))
        let taken = try SharePasteboard.take(id: stored.id)
        #expect(taken == stored)
        #expect(SharePasteboard.pasteboard.data(forType: .init(ShareTransfer.payloadType)) == nil)
    }
}
