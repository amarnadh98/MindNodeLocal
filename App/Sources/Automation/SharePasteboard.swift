import AppKit
import Foundation
import MapAutomation

/// The app's side of the Share extension transfer (SPEC §5.16 F-INT-6,
/// ADR-0044). The extension puts one `StoredShare` on a session-scoped
/// named pasteboard and opens `x-arbor://capture?id=`; this reads that
/// value and clears the channel so a stale capture can never replay.
///
/// A named pasteboard is deliberate: an app group container is not
/// available to the ad-hoc builds SPEC §13 path B ships by default, and
/// the general clipboard belongs to the user.
@MainActor
enum SharePasteboard {
    enum ReadError: Error, Equatable, CustomStringConvertible {
        case noPendingShare
        case mismatchedShare(expected: String, found: String)
        case undecodable

        var description: String {
            switch self {
            case .noPendingShare:
                "Arbor did not find the shared item. Share it again from the app you copied it from."
            case .mismatchedShare(let expected, let found):
                "The shared item did not match this request (\(expected) ≠ \(found)). Share it again."
            case .undecodable:
                "The shared item could not be read. Share it again."
            }
        }
    }

    static var pasteboard: NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name(ShareTransfer.pasteboardName))
    }

    /// The pending share for `id`, clearing the channel in every case.
    static func take(id: String) throws -> StoredShare {
        let channel = pasteboard
        guard
            let data = channel.data(
                forType: NSPasteboard.PasteboardType(ShareTransfer.payloadType))
        else {
            throw ReadError.noPendingShare
        }
        defer { channel.clearContents() }
        let stored: StoredShare
        do {
            stored = try ShareTransfer.decode(data)
        } catch {
            throw ReadError.undecodable
        }
        guard stored.id == id else {
            throw ReadError.mismatchedShare(expected: id, found: stored.id)
        }
        return stored
    }
}
