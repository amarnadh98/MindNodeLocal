import AppKit
import Foundation
import MapAutomation

/// The app's side of the Share extension transfer (SPEC §5.16 F-INT-6,
/// ADR-0044). The extension puts one `StoredShare` on the named
/// `com.arbor.share` pasteboard and opens `x-arbor://capture?id=`; this
/// reads that value and clears the channel so a stale capture can never
/// replay.
///
/// A named pasteboard is deliberate: an app group container is not
/// available to the ad-hoc builds SPEC §13 path B ships by default, and
/// the general clipboard belongs to the user. Any process in the session
/// can read and write the channel, so the id only correlates a request
/// with a payload — it is not authentication (ADR-0044).
@MainActor
enum SharePasteboard {
    enum ReadError: Error, Equatable, CustomStringConvertible {
        case noPendingShare
        case mismatchedShare(expected: String, found: String)
        case tooLarge
        case undecodable

        var description: String {
            switch self {
            case .noPendingShare:
                "Arbor did not find the shared item. Share it again from the app you copied it from."
            case .mismatchedShare(let expected, let found):
                "The shared item did not match this request (\(expected) ≠ \(found)). Share it again."
            case .tooLarge:
                "The shared item is too large for Arbor to import. Share a smaller item."
            case .undecodable:
                "The shared item could not be read. Share it again."
            }
        }
    }

    static var pasteboard: NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name(ShareTransfer.pasteboardName))
    }

    /// The pending share for `id`. The channel is cleared only after a
    /// *matching* id has been read: a mismatched (or undecodable) request
    /// leaves a real pending share alone, so a stray link cannot destroy a
    /// capture the user just made.
    static func take(id: String) throws -> StoredShare {
        let channel = pasteboard
        guard
            let data = channel.data(
                forType: NSPasteboard.PasteboardType(ShareTransfer.payloadType))
        else {
            throw ReadError.noPendingShare
        }
        let stored: StoredShare
        do {
            stored = try ShareTransfer.decode(data)
        } catch let error as ShareTransfer.TransferError {
            switch error {
            case .imageTooLarge, .transferTooLarge:
                throw ReadError.tooLarge
            default:
                throw ReadError.undecodable
            }
        } catch {
            throw ReadError.undecodable
        }
        guard stored.id == id else {
            throw ReadError.mismatchedShare(expected: id, found: stored.id)
        }
        channel.clearContents()
        return stored
    }
}
