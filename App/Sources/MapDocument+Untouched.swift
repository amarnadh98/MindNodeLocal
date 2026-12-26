import AppKit

/// Opening a file takes the place of the blank map the app started with.
extension MapDocument {
    /// A new map nobody has typed in, drawn on or saved.
    var isUntouched: Bool {
        fileURL == nil && autosavedContentsFileURL == nil && !isDocumentEdited && !importedUntitled
            && undoManager?.canUndo != true && undoManager?.canRedo != true
            && windowControllers.allSatisfy { controller in
                let canvas = (controller as? DocumentWindowController)?.canvas
                return controller.window?.attachedSheet == nil && canvas?.isEditingWords != true
                    && canvas?.board.isEditingText != true
            }
    }

    override func showWindows() {
        super.showWindows()
        // Hosted tests keep several documents side by side.
        if !Self.isTestHost { replaceUntouched(in: NSDocumentController.shared.documents) }
    }

    /// Closes the untouched maps in `documents`, if this one has content.
    func replaceUntouched(in documents: [NSDocument]) {
        guard fileURL != nil || importedUntitled else { return }
        for case let other as MapDocument in documents where other !== self && other.isUntouched {
            other.close()
        }
    }
}
