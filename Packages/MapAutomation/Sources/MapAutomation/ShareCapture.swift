import Foundation
import MapCore

/// Share payload → map conversions (SPEC §5.16 F-INT-6). The Share
/// extension never mutates a document: it hands one `SharePayload` to the
/// app, and this type turns that payload into either a brand-new map
/// model (the `x-arbor://new` import path) or ONE grouped `MapCommand`
/// appending under the Inbox node (the Services contract) — so an open
/// document takes exactly one undo step and a closed one exactly one
/// atomic write (ADR-0044).
public enum ShareCapture {
    /// The long edge an imported image is downscaled to before storage
    /// (F-CNT-2's setting default).
    public static let maximumImageLongEdge: Double = 2048
    /// The long edge a node image is displayed at, matching the Media
    /// picker's insert path (a node image, not a wall).
    public static let maximumNodeImageLongEdge: Double = 320

    public enum CaptureError: Error, Equatable, Sendable, CustomStringConvertible {
        case emptyText
        case invalidURL(String)
        case missingImage

        public var description: String {
            switch self {
            case .emptyText: "the shared text has no content"
            case .invalidURL(let raw): "\"\(raw)\" is not a web link"
            case .missingImage: "the shared image did not arrive"
            }
        }
    }

    // MARK: new map

    /// A fresh map model for `payload`, keeping `base`'s identity and
    /// theme (the `x-arbor://new` contract: a share is a new document,
    /// not a command applied to the placeholder).
    public static func newMapModel(
        for payload: SharePayload, in base: MapModel, asset: String? = nil
    ) throws -> MapModel {
        var model: MapModel
        switch payload.content {
        case .text(let raw):
            guard let text = normalizedText(raw) else { throw CaptureError.emptyText }
            model = try OutlineConversion.importModel(from: text)
        case .url(let raw):
            guard let url = webURL(from: raw) else { throw CaptureError.invalidURL(raw) }
            model = MapModel.emptyDocument()
            let node = Node(
                id: UUID().uuidString,
                title: NodeTitle(text: cleanTitle(payload.title) ?? url.host ?? url.absoluteString),
                link: url.absoluteString)
            model.roots = [node.id]
            model.nodes[node.id] = node
        case .image(let pixelSize):
            guard let asset, !asset.isEmpty else { throw CaptureError.missingImage }
            model = MapModel.emptyDocument()
            let node = Node(
                id: UUID().uuidString,
                title: NodeTitle(text: cleanTitle(payload.title) ?? ""),
                image: NodeImage(
                    asset: asset, size: displaySize(pixelSize: pixelSize), placement: .above))
            model.roots = [node.id]
            model.nodes[node.id] = node
        }
        // Identity and document-level look stay the untitled document's
        // (a share carries no theme of its own, ADR-0037).
        model.docID = base.docID
        if model.theme == nil {
            model.theme = base.theme
        }
        if let title = cleanTitle(payload.title) {
            model.title = title
        }
        return model
    }

    // MARK: inbox

    /// ONE grouped command appending `payload` under the Inbox node,
    /// creating the Inbox root when the map has none — the same contract
    /// as `ServicesResponder.appendToInbox`: one undo step on an open
    /// document, one atomic write on a closed one. `asset` is the
    /// content-addressed PNG filename already stored in the package.
    public static func inboxCommand(
        for payload: SharePayload, in model: MapModel, asset: String? = nil
    ) throws -> MapCommand {
        var working = model
        var commands: [MapCommand] = []
        let inboxID = try inboxNode(commands: &commands, working: &working)

        switch payload.content {
        case .text(let raw):
            guard let text = normalizedText(raw) else { throw CaptureError.emptyText }
            let parentID: String
            if let title = cleanTitle(payload.title) {
                // The share sheet's title becomes the item's own node, so
                // a page title plus a selection reads as one branch.
                let node = Node(id: UUID().uuidString, title: NodeTitle(text: title))
                let add = MapCommand.addChild(parent: inboxID, index: nil, node: node)
                try add.apply(to: &working)
                commands.append(add)
                parentID = node.id
            } else {
                parentID = inboxID
            }
            guard
                let insert = try OutlineConversion.insertCommand(
                    fromText: text, parent: parentID,
                    index: working.nodes[parentID]?.children.count ?? 0, in: working)
            else { throw CaptureError.emptyText }
            try insert.apply(to: &working)
            commands.append(insert)

        case .url(let raw):
            guard let url = webURL(from: raw) else { throw CaptureError.invalidURL(raw) }
            let node = Node(
                id: UUID().uuidString,
                title: NodeTitle(text: cleanTitle(payload.title) ?? url.host ?? url.absoluteString),
                link: url.absoluteString)
            let add = MapCommand.addChild(parent: inboxID, index: nil, node: node)
            try add.apply(to: &working)
            commands.append(add)

        case .image(let pixelSize):
            guard let asset, !asset.isEmpty else { throw CaptureError.missingImage }
            let node = Node(
                id: UUID().uuidString,
                title: NodeTitle(text: cleanTitle(payload.title) ?? ""),
                image: NodeImage(
                    asset: asset, size: displaySize(pixelSize: pixelSize), placement: .above))
            let add = MapCommand.addChild(parent: inboxID, index: nil, node: node)
            try add.apply(to: &working)
            commands.append(add)
        }

        guard let first = commands.first else { throw CaptureError.emptyText }
        if commands.count == 1 {
            return first
        }
        return .group(name: "Add to Inbox", commands: commands)
    }

    /// The node titled "Inbox" (case-insensitive, any depth), preferring
    /// a root. The Services menu and every share destination agree on
    /// this one home.
    public static func existingInboxNode(in model: MapModel) -> String? {
        if let rootID = model.roots.first(where: {
            model.nodes[$0]?.title.text.caseInsensitiveCompare("Inbox") == .orderedSame
        }) {
            return rootID
        }
        return
            model.nodes.first {
                $0.value.title.text.caseInsensitiveCompare("Inbox") == .orderedSame
            }?.key
    }

    /// The Inbox node, adding it as a root (through `commands`) when the
    /// map has none.
    private static func inboxNode(
        commands: inout [MapCommand], working: inout MapModel
    ) throws -> String {
        if let existing = existingInboxNode(in: working) {
            return existing
        }
        let node = Node(id: UUID().uuidString, title: NodeTitle(text: "Inbox"))
        let add = MapCommand.addRoot(index: nil, node: node)
        try add.apply(to: &working)
        commands.append(add)
        return node.id
    }

    // MARK: helpers

    /// The node display size for an image captured at `pixelSize`: the
    /// long edge is capped at `cap` and the aspect ratio preserved
    /// (F-CNT-2's insert path).
    public static func displaySize(
        pixelSize: [Double], cap: Double = maximumNodeImageLongEdge
    ) -> [Double] {
        guard pixelSize.count >= 2 else { return [cap, cap] }
        let width = max(pixelSize[0], 1)
        let height = max(pixelSize[1], 1)
        let longEdge = max(width, height)
        let scale = longEdge > cap ? cap / longEdge : 1
        return [width * scale, height * scale]
    }

    /// A non-empty, trimmed text payload.
    public static func normalizedText(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A title field as stored: trimmed, empty reads as "no title".
    public static func cleanTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A validated web URL (F-CNT-4's allow-list: http/https only; a
    /// file or x-arbor link is not something a share sheet sends).
    public static func webURL(from raw: String) -> URL? {
        guard case .web(let url)? = ArborLink.parse(raw) else { return nil }
        return url
    }
}
