import AppKit
import CanvasKit

/// Undo and redo never leave an empty view: when what is left of the map
/// is somewhere else, the canvas goes there.
extension DocumentWindowController {
    func watchUndo() {
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(undoDidChangeMap(_:)), name: name, object: nil)
        }
    }

    @objc private func undoDidChangeMap(_ notification: Notification) {
        guard let manager = notification.object as? UndoManager, manager === document?.undoManager else { return }
        // The canvas catches up with the model first.
        Task { @MainActor [weak self] in self?.showMapIfOutOfView() }
    }

    func showMapIfOutOfView() {
        guard !canvas.isEditing, canvas.window != nil, let scene = canvas.scene else { return }
        let frames = scene.nodes.values.map(\.frame) + scene.drawings.map(\.paintBounds)
        let view = canvas.camera.visibleRect(viewportSize: canvas.bounds.size)
        guard !frames.isEmpty, !frames.contains(where: view.intersects) else { return }
        canvas.zoomToFit(animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}
