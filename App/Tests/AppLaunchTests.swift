import AppKit
import Testing

@testable import Arbor

/// The app must actually install its delegate at launch. `@main` alone
/// never created it (there is no main nib), so the running app had no
/// menus, Library, hotkey, Services or URL handling while every test that
/// built an `AppDelegate()` by hand still passed.
@MainActor
struct AppLaunchTests {
    @Test func launchInstallsTheAppDelegate() {
        #expect(NSApp.delegate === AppDelegate.shared)
        // `applicationDidFinishLaunching` ran: the full menu bar, not
        // just AppKit's default app menu.
        #expect((NSApp.mainMenu?.numberOfItems ?? 0) > 1)
    }

    /// A launch with nothing open must show something: a new map, or the
    /// first-launch welcome (which offers "New Map").
    @Test func launchWithNothingOpenStartsANewMap() {
        #expect(AppDelegate.opensUntitledMap(welcomeShowing: false, isTestHost: false))
        #expect(!AppDelegate.opensUntitledMap(welcomeShowing: true, isTestHost: false))
        #expect(!AppDelegate.opensUntitledMap(welcomeShowing: false, isTestHost: true))
    }

    /// Opening a file takes the place of a blank map, and of nothing else.
    @Test func anOpenedFileReplacesOnlyUntouchedMaps() throws {
        func map() -> MapDocument {
            let document = MapDocument()
            NSDocumentController.shared.addDocument(document)
            document.makeWindowControllers()
            // As in use: the new map's title is open for typing.
            for controller in document.windowControllers { controller.showWindow(nil) }
            return document
        }
        let blank = map()
        let typed = map()
        let canvas = try #require((typed.windowControllers.first as? DocumentWindowController)?.canvas)
        #expect(canvas.isEditing && typed.isUntouched)
        canvas.beginEditing(nodeID: try #require(typed.model.roots.first), prefill: "Half a thought")
        #expect(!typed.isUntouched)
        let used = map()
        used.updateChangeCount(.changeDone)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).md")
        try Data("# Plan\n- One\n".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let opened = try DocumentImporter.openForeignDocument(at: source)
        defer { for document in [used, typed, opened] { document.close() } }
        #expect(opened.isDocumentEdited && !opened.isUntouched)

        blank.replaceUntouched(in: [used, opened])
        opened.replaceUntouched(in: [blank, used, typed, opened])
        let left = NSDocumentController.shared.documents
        #expect(!left.contains(blank) && left.contains(used) && left.contains(typed) && left.contains(opened))
    }
}
