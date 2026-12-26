import AppKit

/// What a right-click landed on (SPEC §6.2).
public enum CanvasMenuTarget: Equatable, Sendable {
    case node, drawing, connection, boundary, canvas
}

extension CanvasView {
    /// Right-click, or Control-click. Whatever is under the pointer is
    /// selected first — unless it already is, so a multi-selection keeps —
    /// and the host supplies the menu for it.
    public override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        // The floating bars, the minimap and text fields answer themselves.
        if let superview, hitTest(superview.convert(event.locationInWindow, from: nil)) !== self {
            return nil
        }
        return contextMenu(at: point)
    }

    /// The menu for a view point, with its target selected.
    public func contextMenu(at point: CGPoint) -> NSMenu? {
        guard let onContextMenu else { return nil }
        if nodeTextEditor.editingNodeID != nil { nodeTextEditor.commit(next: .none) }
        if connectionLabelEditor.isEditing { connectionLabelEditor.commit() }
        board.commitText()
        pendingConnectionSource = nil
        window?.makeFirstResponder(self)
        return onContextMenu(selectForMenu(at: point), camera.modelPoint(for: point))
    }

    /// Opens the menu without a pointer (VoiceOver's "show menu").
    func showContextMenu(at point: CGPoint) {
        // After the caller has its answer: tracking a menu blocks.
        Task { @MainActor [weak self] in
            guard let self, let menu = contextMenu(at: point) else { return }
            menu.popUp(positioning: nil, at: point, in: self)
        }
    }

    /// Hit-tests in the order a click does.
    private func selectForMenu(at point: CGPoint) -> CanvasMenuTarget {
        let model = camera.modelPoint(for: point)
        func pick(_ id: String) -> CanvasMenuTarget {
            if !board.selection.contains(id) { board.select([id]) }
            return .drawing
        }
        if let ink = board.hit(model, front: true) { return pick(ink.element.id) }
        if let id = connectionID(at: point) {
            board.select([])
            setSelection([])
            if !selectedConnectionIDs.contains(id) { setConnectionSelection([id]) }
            return .connection
        }
        if let id = nodeID(at: point) {
            board.select([])
            if !selection.contains(id) { setSelection([id]) }
            return .node
        }
        if let id = boundaryID(at: point) {
            board.select([])
            setSelection([])
            setBoundarySelection([id])
            return .boundary
        }
        if let shape = board.hit(model, front: false) { return pick(shape.element.id) }
        board.select([])
        setSelection([])
        clearRelationSelection()
        return .canvas
    }
}
