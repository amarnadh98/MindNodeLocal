import AppKit
import Foundation
import ImageIO
import MapAutomation
import UniformTypeIdentifiers

/// Turns the host's shared item providers into the app's one wire payload
/// (SPEC §5.16 F-INT-6, ADR-0044). The extension is deliberately thin:
/// it downscales an image to F-CNT-2's 2048 px long edge and hands over
/// bytes; all map building happens in the app.
///
/// Main-actor by design: `NSExtensionItem`/`NSItemProvider` are not
/// `Sendable`, and the share sheet is a single small item — the loads
/// stay on the main actor rather than crossing an isolation boundary.
@MainActor
enum ShareItemReader {
    struct Reading: Sendable {
        var payload: SharePayload
        var imageData: Data?
        /// The host's page/selection title, offered as a default for the
        /// sheet's title field.
        var suggestedTitle: String?
    }

    /// The first supported attachment wins: an image, else a web URL,
    /// else text. A share with nothing Arbor can store reads as nil.
    static func read(_ items: [NSExtensionItem]) async -> Reading? {
        let providers = items.flatMap { $0.attachments ?? [] }
        let suggestedTitle = items.compactMap { item in
            let candidate = item.attributedContentText?.string ?? item.attributedTitle?.string
            return candidate?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first(where: { !$0.isEmpty })

        for provider in providers {
            let isImage = provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
            if isImage, let raw = await data(for: .image, from: provider), let png = pngData(from: raw) {
                return Reading(
                    payload: SharePayload(
                        destination: .newMap,
                        content: .image(pixelSize: png.pixelSize)),
                    imageData: png.data,
                    suggestedTitle: suggestedTitle)
            }
        }
        for provider in providers {
            let isURL = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            if isURL, let url = await url(from: provider) {
                return Reading(
                    payload: SharePayload(
                        destination: .newMap, content: .url(url.absoluteString)),
                    suggestedTitle: suggestedTitle)
            }
        }
        for provider in providers {
            let isText = provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            if isText, let text = await text(from: provider) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                return Reading(
                    payload: SharePayload(destination: .newMap, content: .text(text)),
                    suggestedTitle: nil)
            }
        }
        return nil
    }

    // MARK: providers

    private static func data(for type: UTType, from provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private static func url(from provider: NSItemProvider) async -> URL? {
        if let raw = await urlText(from: provider), let url = URL(string: raw), url.scheme != nil {
            return url
        }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { value, _ in
                continuation.resume(returning: value)
            }
        }
    }

    private static func urlText(from provider: NSItemProvider) async -> String? {
        guard let data = await data(for: .url, from: provider) else { return nil }
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func text(from provider: NSItemProvider) async -> String? {
        if let data = await data(for: .plainText, from: provider) {
            return String(data: data, encoding: .utf8)
        }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { value, _ in
                continuation.resume(returning: value)
            }
        }
    }

    // MARK: images

    /// The PNG the app stores, downscaled to the long-edge import limit
    /// (F-CNT-2) and the pixel size the node display size is computed
    /// from. HEIC/TIFF/JPEG all arrive here through ImageIO.
    static func pngData(from raw: Data) -> (data: Data, pixelSize: [Double])? {
        guard let source = CGImageSourceCreateWithData(raw as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(ShareCapture.maximumImageLongEdge),
        ]
        guard
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary)
        else { return nil }
        let output = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                output, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (
            output as Data,
            [Double(image.width), Double(image.height)]
        )
    }
}
