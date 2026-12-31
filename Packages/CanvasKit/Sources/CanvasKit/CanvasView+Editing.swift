import AppKit
import CoreGraphics
import MapCore

/// The editing-facing surface of the canvas (SPEC §11.4, F-EDT-1/2). The
/// stored `nodeTextEditor` lives on `CanvasView` itself; this extension
/// is the API the host drives: begin/commit, host callbacks and overlay
/// sync.
extension CanvasView {
    /// The open text box follows a changed map.
    func reconcileTextEditors() {
        nodeTextEditor.reconcileWithScene()
        connectionLabelEditor.syncPosition()
    }

    /// True while a node's title is being edited inline.
    public var isEditing: Bool { nodeTextEditor.editingNodeID != nil }
    /// A title is open and has words in it (a new map opens with an empty one).
    public var isEditingWords: Bool { isEditing && nodeTextEditor.hasText }

    /// The node being edited, if any.
    public var editingNodeID: String? { nodeTextEditor.editingNodeID }

    /// Host hook for every commit: perform the one `editText` command and
    /// the post-commit create (F-EDT-1).
    public var onEditingCommit: ((String, NodeTitle, NodeTextEditor.PostCommitAction) -> Void)? {
        get { nodeTextEditor.onCommit }
        set { nodeTextEditor.onCommit = newValue }
    }

    /// Host hook for the live draft: rebuild the scene with it so the
    /// node grows while typing (F-EDT-8).
    public var onEditingDraftChange: ((String, NodeTitle) -> Void)? {
        get { nodeTextEditor.onDraftChange }
        set { nodeTextEditor.onDraftChange = newValue }
    }

    /// Enter edit mode on a node, all text selected (⏎/⌘⏎/F2/double-click,
    /// F-EDT-2). `placeholder` shows a hint while the text is empty — a
    /// hint, never committed text (F-CAN-3).
    public func beginEditing(nodeID: String, placeholder: String? = nil) {
        if window == nil, nodeTextEditor.editsElsewhere?(nodeID) == true { return }
        nodeTextEditor.beginEditing(nodeID: nodeID, placeholder: placeholder)
        // A node made at the edge of the window must not be typed blind.
        revealEditingNode()
    }

    /// Enter edit mode replacing the text with `prefill` — the
    /// spreadsheet-style typing-replaces rule (F-EDT-2).
    public func beginEditing(nodeID: String, prefill: String) {
        nodeTextEditor.beginEditing(nodeID: nodeID, prefill: prefill)
    }

    /// Commits the session (one `editText` command via `onEditingCommit`)
    /// and asks for the post-commit create.
    public func commitEditing(next: NodeTextEditor.PostCommitAction = .none) {
        nodeTextEditor.commit(next: next)
    }

    /// Ends whatever is being typed on the canvas (a node, a connection's
    /// label, a drawing's words) and keeps it.
    public func commitTyping() {
        if isEditing { commitEditing() }
        connectionLabelEditor.commit()
        board.commitText()
    }

    /// Re-positions the overlay at the editing node's current screen rect
    /// (camera or scene changed under it).
    public func syncEditingOverlay() {
        nodeTextEditor.syncPosition()
        connectionLabelEditor.syncPosition()
    }

    /// The editing session's live draft title, if any.
    public var editingDraftTitle: NodeTitle? {
        nodeTextEditor.currentTitle()
    }

    /// Brings the node being typed into view when any of it is outside
    /// (it was just created there, or grew past the edge).
    public func revealEditingNode() {
        guard let id = editingNodeID, let frame = scene?.nodes[id]?.frame else { return }
        reveal(frame)
    }

    /// Brings the selected nodes into view, if they are not there yet.
    public func revealSelection() {
        let frame = selection.reduce(CGRect.null) { box, id in
            scene?.nodes[id].map { box.union($0.frame) } ?? box
        }
        if !frame.isNull { reveal(frame) }
    }

    /// Scrolls just far enough to show `frame` with some air around it,
    /// clear of the tools floating along the top.
    func reveal(_ frame: CGRect, margin: CGFloat = 56, duration: CFTimeInterval = CameraEasing.fitDuration) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let current = cameraDestination
        let strip = min(topStrip, bounds.height / 2)
        let below = Camera(
            origin: CGPoint(x: current.origin.x, y: current.origin.y + strip / current.scale), scale: current.scale)
        var target = SpatialNavigator.scrollIntoView(
            camera: below, viewport: CGSize(width: bounds.width, height: bounds.height - strip),
            frame: frame, margin: margin)
        target.origin.y -= strip / current.scale
        // Not under the minimap either: the shorter way out of its corner.
        if let minimap = subviews.first(where: { $0 is MinimapView && !$0.isHidden })?.frame {
            let corner = target.screenPoint(for: frame.origin)
            let shown = CGRect(
                x: corner.x, y: corner.y, width: frame.width * target.scale, height: frame.height * target.scale)
            let gap: CGFloat = 32
            if shown.insetBy(dx: -8, dy: -8).intersects(minimap) {
                let left = shown.maxX + gap - minimap.minX
                let up = shown.maxY + gap - minimap.minY
                if left < up { target.origin.x += left / target.scale } else { target.origin.y += up / target.scale }
            }
        }
        guard abs(target.origin.x - current.origin.x) + abs(target.origin.y - current.origin.y) > 0.01 else { return }
        moveCamera(to: target, duration: duration)
    }

    // MARK: keyboard entry points (reached when the canvas itself is
    // first responder and no menu key equivalent claimed the event)

    /// ⏎/⌘⏎/F2 on a single selected node: edit it (F-EDT-2).
    func beginEditingSelection() {
        guard selection.count == 1, let id = selection.first else { return }
        beginEditing(nodeID: id)
    }

    /// Typing a printable character on a single selected node replaces its
    /// text (F-EDT-2).
    func beginEditingSelection(prefill: String) {
        // F-CNT-2: Space on a selected node that carries an image opens
        // Quick Look (SPEC §5.4) instead of replacing the title.
        if prefill == " ", selection.count == 1, let id = selection.first,
            dragModel?.nodes[id]?.image != nil, let onQuickLookImage = onQuickLookImage
        {
            onQuickLookImage(id)
            return
        }
        guard selection.count == 1, let id = selection.first else { return }
        beginEditing(nodeID: id, prefill: prefill)
    }

    /// F-EDT-2: a key event that should begin a replace-edit — a single
    /// printable character with no ⌘/⌃ modifier. Plain PUA-range scalars
    /// (⏎/⇥/⎋/⌫ and the function keys) don't qualify.
    func replaceEditText(for event: NSEvent) -> String? {
        guard !isEditing, selection.count == 1 else { return nil }
        guard event.modifierFlags.intersection([.command, .control]).isEmpty else { return nil }
        guard let characters = event.characters, !characters.isEmpty else { return nil }
        for scalar in characters.unicodeScalars {
            guard scalar.value >= 32, !(0xF700...0xF8FF).contains(scalar.value) else { return nil }
        }
        return characters
    }
}

// MARK: clipboard forwarding (F-EDT-9)

/// The map-level clipboard lives up the responder chain — the window
/// controller writes and reads the pasteboard. `NSResponder`'s own
/// implementations of these actions are no-ops that would swallow
/// the message, so the canvas explicitly forwards. While a node is
/// being edited the overlay `NSTextView` is first responder and
/// handles the standard selectors itself; the map never sees them,
/// so the editing session can never lose its keys to the clipboard.
/// (AppKit's `-copy:` & co. aren't exposed to Swift, hence plain
/// `@objc` declarations rather than overrides.)
extension CanvasView {
    @objc public func copy(_ sender: Any?) {
        nextResponder?.tryToPerform(#selector(copy(_:)), with: sender)
    }

    @objc public func cut(_ sender: Any?) {
        nextResponder?.tryToPerform(#selector(cut(_:)), with: sender)
    }

    @objc public func paste(_ sender: Any?) {
        nextResponder?.tryToPerform(#selector(paste(_:)), with: sender)
    }
}
