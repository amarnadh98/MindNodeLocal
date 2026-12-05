import AppKit
import CanvasKit
import CoreGraphics
import Foundation
import MapCore
import Testing

@testable import Arbor

/// The fixtures behind `OutlineDepthTests`: one suite-named
/// `UserDefaults` seam (never the user's real preferences), the shown
/// and unshown document builders, and the thumbnail probe.
extension OutlineDepthTests {
    /// Installs a suite-named `UserDefaults` as `OutlinePreferences`'
    /// seam (and resets it) for `body`, so a test never writes the
    /// user's real preferences and never leaks into another test.
    func withTestPreferences<T>(_ body: () throws -> T) rethrows -> T {
        try withTestPreferencesSuite { _ in try body() }
    }

    /// The same seam, handing `body` the suite it writes through.
    func withTestPreferencesSuite<T>(_ body: (UserDefaults) throws -> T) rethrows -> T {
        let suiteName = "outline-depth-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        let previous = OutlinePreferences.defaults
        OutlinePreferences.defaults = suite
        OutlinePreferences.reset()
        defer {
            OutlinePreferences.reset()
            OutlinePreferences.defaults = previous
            suite.removePersistentDomain(forName: suiteName)
        }
        return try body(suite)
    }

    static func displayedIDs(_ outline: OutlineViewController) -> [String] {
        (0..<outline.outlineView.numberOfRows).compactMap {
            outline.outlineView.item(atRow: $0) as? String
        }
    }

    /// The row's cell view, configured for the current content.
    static func thumbnailVisible(_ outline: OutlineViewController, row: Int) -> Bool {
        let cell =
            outline.outlineView.view(atColumn: 0, row: row, makeIfNecessary: true)
            as? OutlineRowCellView
        return cell?.isThumbnailVisible ?? false
    }

    /// A 2×2 opaque image standing in for a decoded asset.
    static let stampImage: CGImage = {
        let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        return context.makeImage()!
    }()

    static func makeShownDocument() throws -> (MapDocument, DocumentWindowController) {
        try makeDocument(shown: true)
    }

    static func makeDocument(shown: Bool) throws -> (MapDocument, DocumentWindowController) {
        let document =
            try #require(
                try NSDocumentController.shared.makeUntitledDocument(
                    ofType: AppIdentity.documentUTI) as? MapDocument)
        document.makeWindowControllers()
        let controller =
            try #require(document.windowControllers.first as? DocumentWindowController)
        controller.viewStateStore = ViewStateStore(
            baseURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("outline-depth-tests-\(UUID().uuidString)"))
        if shown {
            controller.showWindow(nil)
            controller.canvas.commitEditing()
        }
        document.undoManager?.groupsByEvent = false
        return (document, controller)
    }

    static func keyEvent(_ key: String) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!
    }
}
