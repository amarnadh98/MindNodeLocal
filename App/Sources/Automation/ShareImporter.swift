import AppKit
import Foundation
import ImageIO
import MapAutomation
import MapCore
import UniformTypeIdentifiers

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
        case imageWithoutImagePayload
        case imageUnreadable
        case imageTooLarge
        case inboxDidNotOpen(String)

        var description: String {
            switch self {
            case .cannotCreateDocument: "Arbor could not create a document for the share."
            case .imageNotStored: "Arbor could not store the shared image."
            case .imageWithoutImagePayload:
                "The shared item carried an image where its text or link should be."
            case .imageUnreadable: "The shared image could not be read."
            case .imageTooLarge: "The shared image is too large to import."
            case .inboxDidNotOpen(let reason):
                "The share was filed, but the Inbox map could not be opened: \(reason)"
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
        // The pasteboard is writable by any process in the session, so the
        // image is validated (and, when oversized, downscaled) *before* it
        // becomes a package asset. The payload's claimed pixel size is
        // replaced with the real one.
        let (payload, imageData) = try validated(stored)
        // Content-addressed exactly like MediaCoordinator's insert path,
        // so the command names the bytes before either path stores them.
        let asset = imageData.map { ArborPackage.assetFilename($0, ext: "png") }

        switch payload.destination {
        case .newMap:
            try openNewMap(payload, imageData: imageData, asset: asset)
            return .openedNewMap
        case .inbox:
            guard let url = AutomationSettings.inboxURL() else {
                try openNewMap(payload, imageData: imageData, asset: asset)
                return .openedNewMapBecauseNoInbox
            }
            try appendToInbox(payload, imageData: imageData, asset: asset, at: url)
            return .appendedToInbox
        }
    }

    /// The payload with its image checked and normalised. No image on a
    /// text/link share, and no orphan byte blob either way.
    private static func validated(_ stored: StoredShare) throws -> (SharePayload, Data?) {
        guard let imageData = stored.imageData else { return (stored.payload, nil) }
        guard case .image = stored.payload.content else {
            throw ImportError.imageWithoutImagePayload
        }
        let normalized: ShareImage.Normalized
        do {
            normalized = try ShareImage.normalize(imageData)
        } catch let error as ShareImage.ValidationError {
            switch error {
            case .tooLarge: throw ImportError.imageTooLarge
            case .unreadable: throw ImportError.imageUnreadable
            }
        }
        var payload = stored.payload
        payload.content = .image(pixelSize: normalized.pixelSize)
        return (payload, normalized.data)
    }

    /// A fresh untitled document seeded from the share — no command on a
    /// pristine placeholder, like every import path (SPEC §5.17).
    private static func openNewMap(
        _ payload: SharePayload, imageData: Data?, asset: String?
    ) throws {
        guard
            let document = try NSDocumentController.shared.makeUntitledDocument(
                ofType: AppIdentity.documentUTI
            ) as? MapDocument
        else {
            throw ImportError.cannotCreateDocument
        }
        do {
            if let imageData {
                guard document.addAsset(imageData, ext: "png") == asset else {
                    throw ImportError.imageNotStored
                }
            }
            let model = try ShareCapture.newMapModel(
                for: payload, in: document.model, asset: asset)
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
        _ payload: SharePayload, imageData: Data?, asset: String?, at url: URL
    ) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        // The security scope stays open until the completion below for a
        // closed inbox: `openDocument` reads the package asynchronously,
        // so stopping it on function return would revoke access mid-read.
        var handedToOpen = false
        defer {
            if scoped && !handedToOpen {
                url.stopAccessingSecurityScopedResource()
            }
        }

        if let open = AppMapDirectory.openDocument(matching: url.path) {
            if let imageData {
                guard open.addAsset(imageData, ext: "png") == asset else {
                    throw ImportError.imageNotStored
                }
            }
            let command = try ShareCapture.inboxCommand(
                for: payload, in: open.model, asset: asset)
            try open.store.perform(command)
            open.updateChangeCount(.changeDone)
            open.showWindows()
            return
        }

        // Closed: coordinated read → one grouped command → atomic write,
        // with the image bytes in the same coordination.
        let contents = try HeadlessMapEditor.read(at: url)
        let command = try ShareCapture.inboxCommand(
            for: payload, in: contents.model, asset: asset)
        let assets = imageData.map { [HeadlessMapEditor.PendingAsset(data: $0, ext: "png")] } ?? []
        try HeadlessMapEditor.apply([command], at: url, author: .user, assets: assets)
        // Show where it landed — a share into a closed inbox otherwise
        // finishes with no visible result. The scope closes with the read,
        // and a failure is shown rather than swallowed.
        handedToOpen = true
        NSDocumentController.shared.openDocument(
            withContentsOf: url, display: true
        ) { _, _, error in
            MainActor.assumeIsolated {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
                if let error {
                    AutomationRouter.shared.presentError(
                        ImportError.inboxDidNotOpen(error.localizedDescription).description)
                }
            }
        }
    }
}

/// Validates the image bytes that arrive over the Share channel before
/// the app stores them (ADR-0044). The named pasteboard is writable by
/// any process in the session, so "the extension downscaled it" is not a
/// guarantee: the app decodes with ImageIO, checks the real pixel size and
/// normalises anything above the long-edge limit to PNG.
enum ShareImage {
    /// The long edge the app accepts without downscaling. The extension
    /// already sends ≤ 2048 px (F-CNT-2); this is the outer bound that
    /// keeps a forged envelope from creating a huge asset.
    static let maximumLongEdge = 4096

    enum ValidationError: Error, Equatable, CustomStringConvertible {
        case unreadable
        case tooLarge(Int)

        var description: String {
            switch self {
            case .unreadable: "the shared image could not be decoded"
            case .tooLarge(let bytes): "the shared image is too large (\(bytes) bytes)"
            }
        }
    }

    struct Normalized: Equatable {
        let data: Data
        let pixelSize: [Double]
    }

    /// A decodable PNG no longer than `maximumLongEdge`, plus its pixel
    /// size. Throws `unreadable` for a non-image and `tooLarge` when an
    /// oversized image cannot be brought under the channel's byte cap.
    static func normalize(_ data: Data) throws -> Normalized {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ValidationError.unreadable
        }
        guard
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            width > 0, height > 0
        else {
            throw ValidationError.unreadable
        }
        let longEdge = max(width, height)
        let isPNG = CGImageSourceGetType(source) == UTType.png.identifier as CFString
        // The common path: a real PNG already inside the limit keeps its
        // exact bytes (the extension's own output).
        if isPNG && longEdge <= maximumLongEdge {
            return Normalized(data: data, pixelSize: [Double(width), Double(height)])
        }

        // Oversized or foreign-format: decode (honouring EXIF orientation)
        // and re-encode as PNG at the capped long edge.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumLongEdge,
        ]
        guard
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else {
            throw ValidationError.unreadable
        }
        let output = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                output, UTType.png.identifier as CFString, 1, nil)
        else {
            throw ValidationError.unreadable
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ValidationError.unreadable
        }
        let png = output as Data
        guard png.count <= ShareTransfer.maximumImageBytes else {
            throw ValidationError.tooLarge(png.count)
        }
        return Normalized(data: png, pixelSize: [Double(image.width), Double(image.height)])
    }
}
