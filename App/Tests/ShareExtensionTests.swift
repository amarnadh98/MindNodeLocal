import AppKit
import Foundation
import ImageIO
import MapAutomation
import MapCore
import Testing
import UniformTypeIdentifiers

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

    /// A real PNG of the requested pixel size: the app now validates the
    /// bytes it is handed, so a placeholder Data is not enough.
    private func pngData(width: Int, height: Int) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.systemTeal.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(
                output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func pixelSize(of png: Data) throws -> [Int] {
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let properties = try #require(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let width = try #require((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue)
        let height = try #require((properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue)
        return [width, height]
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
        let png = try pngData(width: 400, height: 200)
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

    /// Any process in the session can open `x-arbor://capture?id=…`. A
    /// wrong id must report the mismatch without destroying the share the
    /// user just staged.
    @Test func aMismatchedCaptureLeavesThePendingShareIntact() throws {
        let stored = try stage(
            SharePayload(destination: .newMap, content: .text("keep me")))
        #expect(
            throws: SharePasteboard.ReadError.mismatchedShare(
                expected: "not-the-id", found: stored.id)
        ) {
            _ = try SharePasteboard.take(id: "not-the-id")
        }
        #expect(SharePasteboard.pasteboard.data(forType: .init(ShareTransfer.payloadType)) != nil)

        // The real id still finds and consumes it.
        #expect(try SharePasteboard.take(id: stored.id) == stored)
        #expect(SharePasteboard.pasteboard.data(forType: .init(ShareTransfer.payloadType)) == nil)
    }

    /// The app validates the bytes itself: an image over the long-edge
    /// limit is downscaled before it becomes an asset, whatever the
    /// envelope claimed.
    @Test func captureDownscalesAnOversizedImage() throws {
        let png = try pngData(width: 5000, height: 2500)
        let stored = try stage(
            SharePayload(
                destination: .newMap, title: "Huge",
                content: .image(pixelSize: [5000, 2500])),
            imageData: png)
        try AutomationRouter.shared.apply(.capture(id: stored.id))

        let created = try #require(untitledDocuments(named: "Huge").last)
        defer { closeWithoutPrompt(created) }
        let root = try #require(created.model.roots.first)
        let asset = try #require(created.model.nodes[root]?.image?.asset)
        let storedData = try #require(created.assetData(asset))
        #expect(try pixelSize(of: storedData) == [4096, 2048])
        // The display size follows the validated pixels, not the claim.
        #expect(created.model.nodes[root]?.image?.size == [320, 160])
    }

    @Test func captureRejectsUndecodableImageBytes() throws {
        let stored = StoredShare(
            payload: SharePayload(destination: .newMap, content: .image(pixelSize: [1, 1])),
            imageData: Data("not an image".utf8))
        #expect(throws: ShareImporter.ImportError.imageUnreadable) {
            try ShareImporter.apply(stored)
        }
    }

    /// No orphan assets: a text share carrying bytes is refused before
    /// anything is written.
    @Test func captureRejectsImageBytesOnAPlainTextShare() throws {
        let stored = StoredShare(
            payload: SharePayload(destination: .newMap, content: .text("hello")),
            imageData: try pngData(width: 10, height: 10))
        #expect(throws: ShareImporter.ImportError.imageWithoutImagePayload) {
            try ShareImporter.apply(stored)
        }
    }

    /// A capture URL delivered at launch waits for document restoration
    /// instead of headless-writing the inbox under a restoring document.
    @Test func launchTimeCaptureWaitsForRestoration() throws {
        let stored = try stage(
            SharePayload(destination: .newMap, title: "Queued share", content: .text("wait")))
        let url = try #require(ArborURL.captureURL(id: stored.id))

        // The hosted test host already launched and activated, so its gate
        // is permanently ready. Drive a fresh, pre-restoration gate so the
        // queue path is exercised whatever ran before this test.
        let live = AppDelegate.shared.beginFreshShareCaptureGateForTesting()
        defer { AppDelegate.shared.restoreShareCaptureGate(live) }

        AppDelegate.shared.application(NSApp, open: [url])
        #expect(untitledDocuments(named: "Queued share").isEmpty)
        #expect(AppDelegate.shared.shareCaptures.queue.pending == [stored.id])

        // Launch and restoration finish (active or not, the gate opens).
        AppDelegate.shared.shareCaptures.noteLaunchFinished()
        AppDelegate.shared.shareCaptures.markRestorationFinished()
        let created = try #require(untitledDocuments(named: "Queued share").last)
        defer { closeWithoutPrompt(created) }
        #expect(created.model.nodes[created.model.roots[0]]?.title.text == "wait")
        #expect(AppDelegate.shared.shareCaptures.queue.pending.isEmpty)
    }

    /// The queue's contract, independent of any app/launch state: ids
    /// arriving before `markReady()` are held in order; afterwards they
    /// apply immediately.
    @Test func captureQueueHoldsUntilReadyThenAppliesInOrder() {
        var applied: [String] = []
        let queue = ShareCaptureQueue { applied.append($0) }

        queue.receive(id: "a")
        queue.receive(id: "b")
        #expect(queue.pending == ["a", "b"])
        #expect(applied.isEmpty)

        queue.markReady()
        #expect(applied == ["a", "b"])
        #expect(queue.pending.isEmpty)

        queue.receive(id: "c")
        #expect(applied == ["a", "b", "c"])
        #expect(queue.pending.isEmpty)
    }

    /// The gate's contract: launch alone is not enough while the app is not
    /// yet active; restoration completes the gate. An app already active at
    /// launch has nothing to restore, so captures apply immediately.
    @Test func captureGateWaitsForLaunchAndRestoration() {
        var applied: [String] = []
        let inactive = ShareLaunchGate(
            isAppActive: { false }, apply: { applied.append($0) })
        inactive.receive(id: "before")
        inactive.noteLaunchFinished()
        #expect(applied.isEmpty)
        #expect(inactive.queue.pending == ["before"])
        inactive.markRestorationFinished()
        #expect(applied == ["before"])

        let active = ShareLaunchGate(
            isAppActive: { true }, apply: { applied.append($0) })
        active.noteLaunchFinished()
        active.receive(id: "after")
        #expect(applied == ["before", "after"])
        #expect(active.queue.pending.isEmpty)
    }
}
