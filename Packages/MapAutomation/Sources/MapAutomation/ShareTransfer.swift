import Foundation
import MapCore

/// The transfer envelope between the Share extension and the app
/// (SPEC §5.16 F-INT-6). The two processes share no container — an
/// ad-hoc signed build (SPEC §13 path B) cannot use an app group — so the
/// extension hands the app one encoded value over a named pasteboard
/// (`com.arbor.share`), then opens `x-arbor://capture?id=`. The transfer
/// never touches the user's general clipboard (ADR-0044).
///
/// The named pasteboard is readable and writable by *any* process in the
/// login session, so the value is untrusted input: the id correlates a
/// request with a payload, it does not authenticate the writer.
public struct StoredShare: Equatable, Sendable {
    /// The correlation id the capture URL names.
    public let id: String
    public let payload: SharePayload
    /// PNG bytes for an `.image` payload; nil otherwise.
    public let imageData: Data?

    public init(id: String = UUID().uuidString, payload: SharePayload, imageData: Data? = nil) {
        self.id = id
        self.payload = payload
        self.imageData = imageData
    }
}

/// Encoding for the share transfer channel.
public enum ShareTransfer {
    /// The named pasteboard both sides use. Deliberately not the general
    /// pasteboard: sharing must not clobber the user's clipboard. Any
    /// process in the session can read and write it (ADR-0044).
    public static let pasteboardName = "com.arbor.share"
    /// The custom flavour carrying one encoded `StoredShare`.
    public static let payloadType = "com.arbor.share.payload"
    /// Envelope version, so a future extension can fail closed instead
    /// of misreading today's payload.
    public static let currentVersion = 1
    /// The largest image the channel accepts. The extension downscales to
    /// ≤ 2048 px first (F-CNT-2), which keeps ordinary photos well under
    /// this; the cap only stops a pathological PNG.
    public static let maximumImageBytes = 24 * 1024 * 1024
    /// The largest encoded envelope `decode` will look at. Base64 inflates
    /// an image by 4/3, so twice the image cap leaves room for the JSON
    /// wrapper without ever buffering an unbounded value.
    public static let maximumEncodedBytes = maximumImageBytes * 2

    public enum TransferError: Error, Equatable, Sendable {
        case unsupportedVersion(Int)
        case transferTooLarge(Int)
        case imageTooLarge(Int)
        case unexpectedImage
        case malformed
    }

    private struct Envelope: Codable {
        var version: Int
        var id: String
        var payload: SharePayload
        var image: Data?
    }

    /// The fields needed to decide whether this build can read the rest.
    private struct Header: Codable {
        var version: Int
        var id: String
    }

    /// Encodes one share. Throws `imageTooLarge` before anything is put
    /// on the channel, so the app never starts a capture it cannot get.
    public static func encode(_ share: StoredShare) throws -> Data {
        if let image = share.imageData {
            if image.count > maximumImageBytes {
                throw TransferError.imageTooLarge(image.count)
            }
            // Only an image payload may carry bytes: anything else would
            // leave an asset nothing references.
            guard case .image = share.payload.content else {
                throw TransferError.unexpectedImage
            }
        }
        let envelope = Envelope(
            version: currentVersion, id: share.id, payload: share.payload, image: share.imageData)
        let data = try JSONEncoder().encode(envelope)
        guard data.count <= maximumEncodedBytes else {
            throw TransferError.transferTooLarge(data.count)
        }
        return data
    }

    /// Decodes one share. The version is checked before the payload is
    /// decoded, so a payload from a newer extension fails with
    /// `unsupportedVersion` instead of a generic decode error. The raw
    /// value is size-capped *before* JSONDecoder runs, and the image
    /// bytes are re-checked against `maximumImageBytes`, so a hostile
    /// process on the shared pasteboard cannot force an unbounded decode.
    public static func decode(_ data: Data) throws -> StoredShare {
        guard data.count <= maximumEncodedBytes else {
            throw TransferError.transferTooLarge(data.count)
        }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: data)
        } catch {
            throw TransferError.malformed
        }
        guard header.version == currentVersion else {
            throw TransferError.unsupportedVersion(header.version)
        }
        guard !header.id.isEmpty else { throw TransferError.malformed }
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw TransferError.malformed
        }
        if let image = envelope.image {
            guard image.count <= maximumImageBytes else {
                throw TransferError.imageTooLarge(image.count)
            }
            guard case .image = envelope.payload.content else {
                throw TransferError.unexpectedImage
            }
        }
        return StoredShare(id: envelope.id, payload: envelope.payload, imageData: envelope.image)
    }
}
