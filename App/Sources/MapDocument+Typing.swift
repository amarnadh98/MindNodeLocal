import AppKit

/// The app's principal class (Info.plist): AppKit looks for unsaved
/// documents before it asks the delegate about quitting, so what is still
/// being typed has to be in them earlier than that (F-DOC-2).
@objc(ArborApplication)
final class ArborApplication: NSApplication {
    override func terminate(_ sender: Any?) {
        MapDocument.finishAllTyping()
        super.terminate(sender)
    }
}

extension MapDocument {
    static func finishAllTyping() {
        for case let document as MapDocument in NSDocumentController.shared.documents {
            document.finishTyping()
        }
    }

    /// Before the document closes or the app quits: words still being typed
    /// become part of it, and it counts as edited at once. The undo manager
    /// would only say so after this event, too late for AppKit to save.
    func finishTyping() {
        let before = store.model
        flushOpenNoteEditors()
        commitTyping()
        if store.model != before, !isDocumentEdited { updateChangeCount(.changeDone) }
    }

    func commitTyping() {
        for case let controller as DocumentWindowController in windowControllers {
            controller.canvas.commitTyping()
        }
    }
}
