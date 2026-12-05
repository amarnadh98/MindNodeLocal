import Foundation
import MapCore
import Testing

@testable import MapAutomation

/// F-INT-6's Share extension contracts: a shared payload becomes either a
/// brand-new map model or ONE grouped Inbox command (ADR-0044), and the
/// transfer envelope is versioned and size-capped.
struct ShareCaptureTests {
    private static func base() -> MapModel {
        var model = MapModel.emptyDocument(docID: "share-doc")
        model.theme = ThemeSelection(id: "graphite")
        return model
    }

    private static func payload(
        _ content: SharePayload.Content, title: String? = nil,
        destination: SharePayload.Destination = .newMap
    ) -> SharePayload {
        SharePayload(destination: destination, title: title, content: content)
    }

    // MARK: new map

    @Test func sharedTextBecomesANewMapWithTheBasesIdentity() throws {
        let model = try ShareCapture.newMapModel(
            for: Self.payload(.text("Kitchen\n\tBudget\n\tPaint")), in: Self.base())

        #expect(model.docID == "share-doc")
        #expect(model.theme?.id == "graphite")
        #expect(model.roots.count == 1)
        #expect(model.nodes[model.roots[0]]?.title.text == "Kitchen")
        #expect(model.nodes[model.roots[0]]?.children.count == 2)
        #expect(MapValidator.validate(model).isEmpty)
    }

    @Test func sharedTextTitleNamesTheDocument() throws {
        let model = try ShareCapture.newMapModel(
            for: Self.payload(.text("One line"), title: "  Web clip  "), in: Self.base())
        #expect(model.title == "Web clip")
        #expect(model.nodes[model.roots[0]]?.title.text == "One line")
    }

    @Test func sharedURLCreatesALinkNode() throws {
        let model = try ShareCapture.newMapModel(
            for: Self.payload(.url("https://example.com/article?x=1"), title: "Example"),
            in: Self.base())
        let root = model.nodes[model.roots[0]]
        #expect(root?.title.text == "Example")
        #expect(root?.link == "https://example.com/article?x=1")
        #expect(model.title == "Example")
        #expect(MapValidator.validate(model).isEmpty)
    }

    @Test func sharedURLWithoutATitleIsNamedFromItsHost() throws {
        let model = try ShareCapture.newMapModel(
            for: Self.payload(.url("https://example.com/a/b")), in: Self.base())
        #expect(model.nodes[model.roots[0]]?.title.text == "example.com")
    }

    @Test func sharedImageCreatesAnImageNodeAtThePickerSize() throws {
        let model = try ShareCapture.newMapModel(
            for: Self.payload(.image(pixelSize: [4000, 2000]), title: "Diagram"),
            in: Self.base(), asset: "abc.png")
        let root = model.nodes[model.roots[0]]
        #expect(root?.title.text == "Diagram")
        #expect(root?.image?.asset == "abc.png")
        #expect(root?.image?.size == [320, 160])
        #expect(root?.image?.placement == .above)
    }

    @Test func sharedImageWithoutBytesFails() {
        #expect(throws: ShareCapture.CaptureError.missingImage) {
            try ShareCapture.newMapModel(
                for: Self.payload(.image(pixelSize: [10, 10])), in: Self.base())
        }
    }

    @Test func emptyTextAndForeignLinksFail() {
        #expect(throws: ShareCapture.CaptureError.emptyText) {
            try ShareCapture.newMapModel(for: Self.payload(.text("  \n ")), in: Self.base())
        }
        #expect(throws: ShareCapture.CaptureError.invalidURL("file:///tmp/x")) {
            try ShareCapture.newMapModel(
                for: Self.payload(.url("file:///tmp/x")), in: Self.base())
        }
    }

    // MARK: inbox

    @Test func inboxTextCreatesTheInboxAndAppendsOneGroup() throws {
        var model = FixtureMap.model()
        let command = try ShareCapture.inboxCommand(
            for: Self.payload(.text("Read this"), destination: .inbox), in: model)
        #expect(command.displayName == "Add to Inbox")

        try command.apply(to: &model)
        #expect(MapValidator.validate(model).isEmpty)
        let inboxID = try #require(ShareCapture.existingInboxNode(in: model))
        #expect(model.roots.contains(inboxID))
        #expect(model.nodes[inboxID]?.title.text == "Inbox")
        #expect(
            model.nodes[model.nodes[inboxID]!.children[0]]?.title.text == "Read this")
    }

    @Test func inboxTextUsesTheTitleAsAParentNode() throws {
        var model = FixtureMap.model()
        let command = try ShareCapture.inboxCommand(
            for: Self.payload(
                .text("Selected quote\n\tMore"), title: "Article", destination: .inbox),
            in: model)
        try command.apply(to: &model)

        let inboxID = try #require(ShareCapture.existingInboxNode(in: model))
        let children = model.nodes[inboxID]?.children ?? []
        #expect(children.count == 1)
        let item = model.nodes[children[0]]
        #expect(item?.title.text == "Article")
        #expect(item?.children.count == 1)
        let quote = model.nodes[item?.children.first ?? ""]
        #expect(quote?.title.text == "Selected quote")
        #expect(quote?.children.count == 1)
        #expect(model.nodes[quote?.children.first ?? ""]?.title.text == "More")
    }

    @Test func inboxAppendsUnderAnExistingInboxAsOneCommand() throws {
        var model = FixtureMap.model()
        model.roots.append("inbox")
        model.nodes["inbox"] = Node(id: "inbox", title: NodeTitle(text: "inbox"))

        let command = try ShareCapture.inboxCommand(
            for: Self.payload(.url("https://example.com"), destination: .inbox), in: model)
        // Already has an Inbox: a single addChild, not a group.
        guard case .addChild(let parent, _, let node) = command else {
            Issue.record("expected one addChild")
            return
        }
        #expect(parent == "inbox")
        #expect(node.link == "https://example.com")
        #expect(node.title.text == "example.com")
        #expect(model.nodes["inbox"]?.children.isEmpty == true)
    }

    @Test func inboxImageUsesTheStoredAsset() throws {
        var model = FixtureMap.model()
        let command = try ShareCapture.inboxCommand(
            for: Self.payload(
                .image(pixelSize: [100, 50]), title: "Chart", destination: .inbox),
            in: model, asset: "sha.png")
        try command.apply(to: &model)

        let inboxID = try #require(ShareCapture.existingInboxNode(in: model))
        let item = model.nodes[model.nodes[inboxID]!.children[0]]
        #expect(item?.title.text == "Chart")
        #expect(item?.image?.asset == "sha.png")
        #expect(item?.image?.size == [100, 50])
        #expect(MapValidator.validate(model).isEmpty)
    }

    @Test func displaySizeCapsTheLongEdgeAndKeepsTheAspect() {
        #expect(ShareCapture.displaySize(pixelSize: [640, 320]) == [320, 160])
        #expect(ShareCapture.displaySize(pixelSize: [100, 50]) == [100, 50])
        #expect(ShareCapture.displaySize(pixelSize: [50, 400]) == [40, 320])
        #expect(ShareCapture.displaySize(pixelSize: []) == [320, 320])
    }

    /// The closed-document half (F-INT-6 + F-INT-4): the image bytes land
    /// in the same coordinated write as the command that references them.
    @Test func headlessInboxImageWritesTheAssetInTheSameEdit() throws {
        let directory = try FixtureMap.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Reno.arbor")
        try FixtureMap.write(at: url)
        let data = Data("png-bytes".utf8)
        let asset = ArborPackage.assetFilename(data, ext: "png")

        let before = try HeadlessMapEditor.read(at: url)
        let command = try ShareCapture.inboxCommand(
            for: Self.payload(
                .image(pixelSize: [20, 10]), title: "Shot", destination: .inbox),
            in: before.model, asset: asset)
        try HeadlessMapEditor.apply(
            [command], at: url, author: .user,
            assets: [.init(data: data, ext: "png")])

        let after = try HeadlessMapEditor.read(at: url)
        let inboxID = try #require(ShareCapture.existingInboxNode(in: after.model))
        let item = after.model.nodes[after.model.nodes[inboxID]!.children[0]]
        #expect(item?.image?.asset == asset)
        #expect(item?.title.text == "Shot")
        let root = try FileWrapper(url: url, options: [])
        #expect(ArborPackage.assetData(asset, in: root) == data)
        #expect(after.validationErrors.isEmpty)
    }

    // MARK: transfer envelope

    @Test func envelopeRoundTripsAndKeepsTheImage() throws {
        let share = StoredShare(
            id: "share-1",
            payload: Self.payload(.image(pixelSize: [10, 20]), title: "Pic"),
            imageData: Data("png".utf8))
        let decoded = try ShareTransfer.decode(try ShareTransfer.encode(share))
        #expect(decoded == share)

        let text = StoredShare(id: "share-2", payload: Self.payload(.text("hi")))
        #expect(try ShareTransfer.decode(try ShareTransfer.encode(text)) == text)
    }

    @Test func envelopeRefusesFutureVersionsAndOversizeImages() throws {
        let good = try ShareTransfer.encode(
            StoredShare(payload: Self.payload(.text("hi"))))
        var object = try #require(
            try JSONSerialization.jsonObject(with: good) as? [String: Any])
        object["version"] = 99
        let future = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: ShareTransfer.TransferError.unsupportedVersion(99)) {
            try ShareTransfer.decode(future)
        }
        #expect(throws: ShareTransfer.TransferError.malformed) {
            try ShareTransfer.decode(Data("not json".utf8))
        }
        let huge = StoredShare(
            payload: Self.payload(.image(pixelSize: [1, 1])),
            imageData: Data(count: ShareTransfer.maximumImageBytes + 1))
        #expect(throws: ShareTransfer.TransferError.imageTooLarge(ShareTransfer.maximumImageBytes + 1)) {
            try ShareTransfer.encode(huge)
        }
    }

    /// The named pasteboard is writable by any process in the session, so
    /// decode refuses an unbounded value before JSONDecoder ever runs.
    @Test func decodeRefusesAnOversizedRawValueBeforeParsing() {
        let oversized = Data(count: ShareTransfer.maximumEncodedBytes + 1)
        #expect(
            throws: ShareTransfer.TransferError.transferTooLarge(
                ShareTransfer.maximumEncodedBytes + 1)
        ) {
            try ShareTransfer.decode(oversized)
        }
    }

    @Test func decodeEnforcesTheImageCap() throws {
        let small = try ShareTransfer.encode(
            StoredShare(
                id: "oversized-image",
                payload: Self.payload(.image(pixelSize: [1, 1])),
                imageData: Data("png".utf8)))
        var object = try #require(
            try JSONSerialization.jsonObject(with: small) as? [String: Any])
        let oversized = Data(count: ShareTransfer.maximumImageBytes + 1)
        object["image"] = oversized.base64EncodedString()
        let forged = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: ShareTransfer.TransferError.imageTooLarge(oversized.count)) {
            try ShareTransfer.decode(forged)
        }
    }

    /// A text or link share never carries bytes: an image on one would be
    /// an asset nothing references.
    @Test func imageBytesAreRefusedOnTextAndLinkShares() throws {
        let textWithImage = StoredShare(
            payload: Self.payload(.text("hi")), imageData: Data("png".utf8))
        #expect(throws: ShareTransfer.TransferError.unexpectedImage) {
            try ShareTransfer.encode(textWithImage)
        }

        let encoded = try ShareTransfer.encode(
            StoredShare(id: "text-with-image", payload: Self.payload(.text("hi"))))
        var object = try #require(
            try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["image"] = Data("png".utf8).base64EncodedString()
        let forged = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: ShareTransfer.TransferError.unexpectedImage) {
            try ShareTransfer.decode(forged)
        }
    }

    // MARK: capture URL

    @Test func captureURLCarriesTheId() throws {
        let url = try #require(ArborURL.captureURL(id: "abc-123"))
        #expect(url.absoluteString == "x-arbor://capture?id=abc-123")
        #expect(try ArborURL.parse(url) == .capture(id: "abc-123"))
    }
}
