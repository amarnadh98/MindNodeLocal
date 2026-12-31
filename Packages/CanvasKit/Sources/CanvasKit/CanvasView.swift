import AppKit
import CoreGraphics
import MapCore
import MapRender

/// The mind-map canvas: a flipped `NSView` that renders a `CanvasScene`
/// through a camera and a virtualized Core Animation layer tree (SPEC
/// §11.4 — `CanvasLayerTree`): the camera is a `sublayerTransform`, one
/// pooled layer per visible node rasterized by the shared
/// `NodeRenderer`, one shape layer per visible branch, and relayouts
/// animate per §7.6. Pan with two-finger scroll (content follows the
/// fingers), zoom with pinch (anchored at the cursor),
/// ⌘+/⌘−/⌘0/⌘9/⌘* step, fit and zoom-to-selection per F-CAN-2. Click
/// and ⌘-click select, drag on empty canvas rubber-bands (F-CAN-4).
///
/// Zoom steps are exposed as methods so the View menu can target them
/// with key equivalents (§14.1: reachable from menus); the canvas handles
/// the keys itself when it is first responder.
public final class CanvasView: NSView {
    /// Accessibility hooks + the row element cache (SPEC §11.6); see
    /// CanvasView+Accessibility.swift.
    public let accessibility = CanvasAccessibility()

    /// F-FOC overlay state (find rings, focus/zen dimming); see
    /// CanvasOverlays.swift. State lives on the object so the hooks in
    /// this view stay one-liners.
    public let overlays = CanvasOverlays()

    public var scene: CanvasScene? {
        didSet {
            // Spatial-grid sync first (the apply below culls through it):
            // a scene that follows a previous one updates only the cells
            // of added/removed/moved nodes — the diff the layer tree will
            // apply anyway (§11.8's keystroke path); the first scene (and a
            // nil one) rebuilds the grid outright.
            let diff = syncGrid(previous: layerTree.scene)
            accessibility.needsRebuild = true
            // A connection whose endpoints fell out of the scene (folded
            // or deleted) drops out of the overlay selection too.
            pruneConnectionSelection()
            // The editing node's frame may have moved (or vanished) in
            // the rebuilt scene; the overlay follows or tears down.
            reconcileTextEditors()
            applyScene(
                animated: oldValue != nil && !isEditing && !nextApplyIsInstant,
                precomputedDiff: diff)
            nextApplyIsInstant = false
            updateRubberBandLayer()
            board.sceneDidChange()
            needsDisplay = true
        }
    }

    /// The hand-drawn layer (ADR-0049): tools, shapes, arrows, ink.
    public let board = DrawingBoard()

    /// Host entry for the §7.6 opt-outs: applies `newScene` with or
    /// without the relayout animation (initial load and live typing
    /// growth stay instant). Setting `scene` directly animates every
    /// relayout — F-LAY-13 — except while an editing session is open.
    public func setScene(_ newScene: CanvasScene, animated: Bool) {
        if !animated {
            nextApplyIsInstant = true
        }
        scene = newScene
    }

    /// F-AI-2 ghost suggestions: AI-proposed children rendered as a
    /// dashed, 50%-opacity overlay — never model nodes until accepted.
    /// The public surface lives in CanvasView+Ghosts.swift; the storage
    /// + overlay here because the camera path must re-pin it.
    var ghostStorage: GhostPresentation?

    let ghostOverlay = GhostOverlay()

    public var camera: Camera {
        didSet {
            guard camera != oldValue else { return }
            clampCameraScale()
            // The camera is a sublayerTransform: pan and zoom move
            // layers, never re-raster them (SPEC §11.4). The editing
            // overlay is re-positioned, never re-rendered.
            layerTree.updateCamera(
                camera: camera, viewport: bounds.size, backingScale: backingScale)
            ensureTreeHosted()
            syncEditingOverlay()
            ghostOverlay.updateCamera(camera: camera)
            board.cameraDidChange()
            // F-CAN-8: the host debounces a view-state save per camera
            // move; the camera itself is not model state.
            onCameraChange?()
        }
    }

    /// Called after any camera change (pan, zoom, programmatic) so the
    /// host can persist view state (F-CAN-8, ADR-0005).
    public var onCameraChange: (() -> Void)?

    /// Read-only to hosts (`setSelection` is the mutation surface); the
    /// module-internal setter lets the selection extension in
    /// CanvasView+Selection.swift own the exclusivity rules.
    public internal(set) var selection: Set<String> = [] {
        didSet {
            accessibilitySelectionDidChange(from: oldValue)
            // Nodes and drawings are never selected together.
            if !selection.isEmpty { board.select([]) }
        }
    }

    /// The inline editing overlay (SPEC §11.4); owns the TextKit 2 text
    /// view and the session state.
    public let nodeTextEditor = NodeTextEditor()

    /// The virtualized layer tree (SPEC §11.4): camera transform,
    /// pooled per-visible-node layers, branch shape layers, relayout
    /// animation.
    let layerTree = CanvasLayerTree()

    /// F-CAN-5: double-click on empty canvas → the host creates a
    /// floating root at this model point and enters edit mode.
    public var onCreateFloatingNode: ((CGPoint) -> Void)?

    /// A click on a Node Well "+" (SPEC §6.2): add a child to the node on
    /// that side. The host performs the command and starts editing it.
    public var onAddChildAtHandle: ((String, AddHandleSide) -> Void)?

    /// ⌫ / ⌦ on the canvas (F-EDT-4): `nodeOnly` is ⌥ (delete the node and
    /// promote its children). Handled here as well as by the Edit ▸
    /// Delete menu equivalents so the key works whatever the menu state.
    public var onDeleteSelection: ((_ nodeOnly: Bool) -> Void)?

    /// F-LAY-14: the user clicked a folded node's count pill → the host
    /// performs ONE `setFolded(id:, folded: false)` undo step.
    public var onUnfoldPill: ((String) -> Void)?

    /// True until the host has run the first `zoomToFit` against the
    /// window's real on-screen content size (windows open at the creation
    /// frame and resize with the window frame).
    public var needsInitialFit = true
    /// Height of the tools the host floats along the top edge; fitting
    /// keeps the content clear of them.
    public var topStrip: CGFloat = 0

    /// Called after any selection change caused by canvas interaction.
    public var onSelectionChange: ((Set<String>) -> Void)?

    /// The model the scene was built from, so drag-to-reparent resolves
    /// drop targets (F-EDT-5) and spatial navigation resolves sibling
    /// order and roots (F-CAN-4). Maintained by the host alongside
    /// `scene`; the view reads it and never mutates it.
    public var dragModel: MapModel? {
        didSet { accessibility.needsRebuild = true }
    }

    /// Called with the one command a finished node drag produced (nil
    /// when the drop resolved to nothing). The host performs it through
    /// its MapStore — one undo step — and keeps the selection on the
    /// given ids. The view never mutates the model.
    public var onDrop: ((MapCommand?, Set<String>) -> Void)?

    /// F-AI-2: called when the user clicks a ghost suggestion — the
    /// host accepts exactly that one suggestion (one undo step).
    public var onGhostAccept: ((String) -> Void)?

    /// Drag state (F-EDT-5); the interaction logic lives in
    /// CanvasView+Drag.swift.
    var drag: DragState? {
        didSet { syncSelectionRings() }
    }

    /// Space-drag pan state (F-CAN-1, ADR-0033); the interaction logic
    /// lives in CanvasView+Pan.swift.
    var spacePan = SpacePanState()

    /// The node under the pointer (SPEC §6.2): hovering it reveals its
    /// Node Well "+" without a click. The tracking + grace-zone logic
    /// and every update live in CanvasView+Hover.swift.
    var hoverNodeID: String?

    /// M3's decoration surface closures + highlight state; see
    /// CanvasView+Decorations.swift.
    let decorationActions = DecorationActions()

    /// F-REL-1: the selected connections (rendered with a halo, ⌫
    /// deletes them). The view never mutates the model — the host
    /// performs the commands these interactions request.
    public internal(set) var selectedConnectionIDs: Set<String> = []
    /// F-REL-2: the selected boundaries (rendered with a halo). A
    /// boundary is selected by clicking its outline; the node and
    /// relation selections are exclusive.
    public internal(set) var selectedBoundaryIDs: Set<String> = []
    /// F-REL-1: the ⌘L source — the next node click makes a connection.
    var pendingConnectionSource: String? {
        didSet { syncSelectionRings() }
    }
    /// A live midpoint-handle drag (F-REL-1); see
    /// CanvasView+Connections.swift.
    var relationDrag: RelationHandleDrag?
    /// The inline connection-label editor overlay (F-REL-1), the same
    /// overlay approach the node editor uses.
    let connectionLabelEditor = ConnectionLabelEditor()
    /// The live curve preview while a handle is dragged (model-space
    /// path, camera transform — no raster).
    let relationPreviewLayer = CAShapeLayer()

    /// Called with the pair a ⌘L-next-click connection creates
    /// (F-REL-1); the host performs ONE `addConnection` through its
    /// `MapStore`.
    public var onCreateConnection: ((String, String) -> Void)?
    /// Called with the one command a connection edit produced (label
    /// commit, handle move, double-click handle reset — F-REL-1); the
    /// host performs it through its `MapStore`.
    public var onMutateConnection: ((MapCommand) -> Void)?

    /// Called whenever the connection or boundary selection changes, so
    /// the inspector's context-aware Style tab follows it (F-STY-2).
    /// Node selection has its own `onSelectionChange`.
    public var onRelationSelectionChange: (() -> Void)?

    /// Called when the system appearance changes, so the host can rebuild
    /// the scene for the new variant (dark mode is part of §14.1).
    public var onEffectiveAppearanceChange: (() -> Void)?

    /// The F-CAN-2 zoom step list: ⌘+ and ⌘− snap to the next stop.
    public static let zoomSteps: [CGFloat] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]

    var grid = SpatialGrid()
    var rubberBandStart: CGPoint?
    var rubberBandRect: NSRect?
    /// The rubber band draws in a shape layer above the content tree
    /// (the view's own drawing sits *under* its sublayers).
    let rubberBandLayer = CAShapeLayer()
    private var lastLayoutSize: CGSize = .zero
    var nextApplyIsInstant = false
    /// Drop target ring, insertion line and connect line of a live drag.
    let dropIndicatorLayer = CAShapeLayer()
    /// The running programmatic camera move; see CanvasView+Camera.swift.
    var cameraAnimation: CameraAnimation?

    public override init(frame frameRect: NSRect) {
        self.camera = Camera()
        super.init(frame: frameRect)
        wantsLayer = true
        nodeTextEditor.canvas = self
        connectionLabelEditor.canvas = self
        configureRelationPreviewLayer()
        rubberBandLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        rubberBandLayer.strokeColor = NSColor.controlAccentColor.cgColor
        rubberBandLayer.lineWidth = 1
        rubberBandLayer.zPosition = 3
        rubberBandLayer.isHidden = true
        layerTree.content.addSublayer(rubberBandLayer)
        board.attach(to: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        self.camera = Camera()
        super.init(coder: coder)
        wantsLayer = true
        nodeTextEditor.canvas = self
        connectionLabelEditor.canvas = self
        configureRelationPreviewLayer()
        rubberBandLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        rubberBandLayer.strokeColor = NSColor.controlAccentColor.cgColor
        rubberBandLayer.lineWidth = 1
        rubberBandLayer.zPosition = 3
        rubberBandLayer.isHidden = true
        layerTree.content.addSublayer(rubberBandLayer)
        board.attach(to: self)
    }

    public override var isFlipped: Bool { true }
    /// Everything on the canvas is a sublayer; the view itself has no
    /// pixels, so AppKit must not allocate and clear a backing store.
    public override var wantsUpdateLayer: Bool { true }
    public override func updateLayer() {}
    public override var acceptsFirstResponder: Bool { true }

    /// ⏎, ⌫, ⎋ and the arrows are menu keys for the mind map; with a
    /// drawing selected they belong to it, so claim them before the menu.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, board.handlesKey(event) {
            return board.keyDown(with: event)
        }
        return super.performKeyEquivalent(with: event)
    }

    /// The theme variant matching this view's effective appearance.
    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChange?()
    }

    // MARK: hit-testing

    public override func layout() {
        super.layout()
        ensureTreeHosted()
        layerTree.root.frame = CGRect(origin: .zero, size: bounds.size)
        if bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            // The viewport changed: re-cull for the new visible set.
            layerTree.updateCamera(
                camera: camera, viewport: bounds.size, backingScale: backingScale)
        }
        needsDisplay = true
    }

    // MARK: events

    public override func keyDown(with event: NSEvent) {
        // ADR-0033: a plain Space down arms Space-drag pan mode
        // (CanvasView+Pan.swift) instead of falling through to the
        // replace-edit; the tap meaning is deferred to keyUp there.
        if handleSpacePanKeyDown(event) || board.keyDown(with: event) {
            return
        }
        let characters = event.charactersIgnoringModifiers ?? ""
        let hasCommand = event.modifierFlags.contains(.command)
        let hasOption = event.modifierFlags.contains(.option)
        let hasShift = event.modifierFlags.contains(.shift)
        switch (characters, hasCommand, hasOption) {
        case ("+", true, false), ("=", true, false):
            zoomStep(.closer)
        case ("-", true, false):
            zoomStep(.farther)
        case ("0", true, false):
            zoomToActualSize()
        case ("9", true, false), ("*", true, false):
            zoomToFit(animated: true)
        case ("0", true, true):
            zoomToSelection(animated: true)
        case ("\u{f700}", false, false), ("\u{f701}", false, false),
            ("\u{f702}", false, false), ("\u{f703}", false, false):
            // F-CAN-4: plain arrows move the selection, ⇧-arrows extend
            // it. These stay keyDown-only — AppKit swallows unmodified
            // arrow equivalents in menu tracking — while the Select menu
            // exposes the same moves as ordinary items (§14.1).
            if let direction = Direction(keyDown: characters) {
                navigate(direction, extending: hasShift)
            }
        case ("\r", false, false) where selectedConnectionIDs.count == 1 && selection.isEmpty:
            // F-REL-1: ⏎ on a single selected connection edits its label.
            beginConnectionLabelEditing()
        case ("\u{1b}", false, false) where pendingConnectionSource != nil:
            // F-REL-1: ⎋ cancels the pending ⌘L connection mode (the
            // menu's Deselect equivalent would otherwise swallow it).
            pendingConnectionSource = nil
        case ("\r", _, false) where !hasShift:
            // ⏎/⌘⏎ edit the selected node (F-EDT-2); ⇧⏎ (new root) and
            // ⌥⏎ (sibling above) fall through to the host's menu actions.
            beginEditingSelection()
        // F2 (Edit Title, §6.1).
        case ("\u{f705}", false, false): beginEditingSelection()
        case ("\u{7f}", false, _), ("\u{f728}", false, _):
            // F-EDT-4: ⌫/⌦ delete the selection, ⌥⌫ the node only.
            if let delete = onDeleteSelection, !isEditing {
                delete(hasOption)
            } else {
                super.keyDown(with: event)
            }
        default:
            if let prefill = replaceEditText(for: event) {
                // Typing a printable character on a selected node replaces
                // its text (F-EDT-2).
                beginEditingSelection(prefill: prefill)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // Any click while editing first commits the session, so the click
        // lands on the committed model (F-EDT-1: ⎋-equivalent behavior).
        if nodeTextEditor.editingNodeID != nil {
            nodeTextEditor.commit(next: .none)
        }
        if connectionLabelEditor.isEditing {
            connectionLabelEditor.commit()
        }
        // ADR-0033: while Space is held the button-down starts a pan
        // (CanvasView+Pan.swift) — no selection, rubber band or node
        // grab, even over a node.
        if handleSpacePanMouseDown(point) {
            return
        }
        if handleToolMouseDown(point, with: event) {
            return
        }
        // ⌘L's next click (F-REL-1): a click on another node makes the
        // connection; a click anywhere else just cancels the mode.
        if pendingConnectionSource != nil {
            completeConnectionMode(at: point)
            return
        }
        // Connection interactions come before node hits (F-REL-1): the
        // stroke selects, the midpoint handle drags, a double-click
        // resets the handle or edits the label.
        if handleRelationMouseDown(point, clickCount: event.clickCount) {
            return
        }
        // A boundary's outline is selectable too (F-REL-2) — after the
        // connections so an overlapping stroke keeps its priority. A
        // node frame under the point wins over the boundary: the
        // boundary's hit band is clamped to its padding, and a click
        // inside the outline still belongs to the node it covers.
        if nodeID(at: point) == nil, handleBoundaryMouseDown(point) {
            return
        }
        // Double-click: a node edits its title (F-EDT-2); empty canvas
        // creates a floating root at the point (F-CAN-5) instead of
        // rubber-banding.
        // F-AI-2: a click on a ghost suggestion accepts that one
        // suggestion — before real-node hit-testing, so the click
        // never selects the node underneath.
        if let ghost = ghostID(at: point), let accept = onGhostAccept {
            accept(ghost)
            return
        }
        if nodeID(at: point) == nil, board.mouseDownBehind(at: point, with: event) {
            return
        }
        if event.clickCount == 2 {
            // F-CNT-7: an attachment badge's double-click Quick Looks
            // its files instead of editing the title.
            if decorationDoubleClick(at: point) {
                needsDisplay = true
                return
            }
            if let id = nodeID(at: point) {
                selection = [id]
                onSelectionChange?(selection)
                syncSelectionRings()
                beginEditing(nodeID: id)
                rubberBandStart = nil
                needsDisplay = true
                return
            }
            if let create = onCreateFloatingNode {
                create(camera.modelPoint(for: point))
                return
            }
        }
        // M3: a decoration click (checkbox, ring, note/link badge)
        // acts on its node instead of selecting + dragging.
        if handleDecorationClick(at: point, with: event) {
            needsDisplay = true
            return
        }
        // F-LAY-14: a click on a folded node's count pill unfolds it —
        // one undo step through the host, no selection change.
        if let foldedID = layerTree.foldedPillID(atModel: camera.modelPoint(for: point)),
            let unfold = onUnfoldPill
        {
            unfold(foldedID)
            return
        }
        if let id = nodeID(at: point) {
            // Selecting a node clears the connection and boundary
            // overlay selections (the selections are exclusive,
            // F-REL-1/2).
            clearRelationSelection()
            if event.modifierFlags.contains(.command) {
                if selection.contains(id) {
                    selection.remove(id)
                } else {
                    selection.insert(id)
                }
            } else {
                selection = [id]
            }
            onSelectionChange?(selection)
            syncSelectionRings()
            drag = .pending(
                PendingDrag(
                    grabbedID: id,
                    startView: point,
                    startModel: camera.modelPoint(for: point),
                    optionDown: event.modifierFlags.contains(.option),
                    commandDown: event.modifierFlags.contains(.command),
                    shiftDown: event.modifierFlags.contains(.shift)))
            rubberBandStart = nil
        } else {
            drag = nil
            rubberBandStart = point
            rubberBandRect = nil
            updateRubberBandLayer()
            if !event.modifierFlags.contains(.command) {
                selection = []
                onSelectionChange?(selection)
                syncSelectionRings()
                clearRelationSelection()
                if !event.modifierFlags.contains(.shift) { board.select([]) }
            }
        }
        needsDisplay = true
    }

    public override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if handleSpacePanMouseDragged(point) || board.mouseDragged(with: event, at: point) {
            return
        }
        if updateRelationDrag(at: point) {
            return
        }
        if handleMouseDragged(point) {
            needsDisplay = true
            return
        }
        guard let start = rubberBandStart else { return }
        rubberBandRect = NSRect(
            x: min(start.x, point.x), y: min(start.y, point.y),
            width: abs(point.x - start.x), height: abs(point.y - start.y))
        updateRubberBandLayer()
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if handleSpacePanMouseUp(point) || board.mouseUp() {
            return
        }
        if finishRelationDrag(at: point) {
            return
        }
        if handleMouseUp(point) {
            needsDisplay = true
            return
        }
        defer {
            rubberBandStart = nil
            rubberBandRect = nil
            updateRubberBandLayer()
            needsDisplay = true
        }
        guard let start = rubberBandStart else { return }
        let rect = CGRect(
            x: min(start.x, point.x), y: min(start.y, point.y),
            width: abs(point.x - start.x), height: abs(point.y - start.y))
        guard rect.width > 2, rect.height > 2 else { return }
        let modelRect = CGRect(
            x: camera.modelPoint(for: rect.origin).x,
            y: camera.modelPoint(for: rect.origin).y,
            width: rect.width / camera.scale,
            height: rect.height / camera.scale)
        let hits = grid.ids(intersecting: modelRect)
        let drawn = board.ids(in: modelRect)
        if !drawn.isEmpty, drawn.count >= hits.count {
            // Whichever half of the document the marquee mostly caught.
            let adds = !event.modifierFlags.isDisjoint(with: [.command, .shift])
            board.select(adds ? board.selection.union(drawn) : drawn)
            return
        }
        if event.modifierFlags.contains(.command) {
            selection.formUnion(hits)
        } else {
            selection = hits
        }
        if !selection.isEmpty {
            clearRelationSelection()
        }
        onSelectionChange?(selection)
        syncSelectionRings()
    }
}

/// First-responder actions the View menu targets, so the zoom commands
/// work even before the canvas has been clicked (§14.1: reachable from
/// menus).
extension CanvasView {
    @objc public func zoomInAction(_ sender: Any?) {
        zoomStep(.closer)
    }

    @objc public func zoomOutAction(_ sender: Any?) {
        zoomStep(.farther)
    }

    @objc public func actualSizeAction(_ sender: Any?) {
        zoomToActualSize()
    }

    @objc public func zoomToFitAction(_ sender: Any?) {
        zoomToFit(animated: true)
    }

    @objc public func zoomToSelectionAction(_ sender: Any?) {
        zoomToSelection(animated: true)
    }
}

/// The F-CAN-2 camera actions (zoom steps, fit, actual size) — an
/// extension so the class body stays reviewable.
extension CanvasView {
    // MARK: camera actions

    /// Pans by a screen-space delta. The canvas is flipped and follows
    /// natural scrolling: a positive delta moves the *content* with the
    /// fingers, so the camera origin moves the opposite way (the same
    /// `origin -= delta` an `NSClipView` applies).
    public func panByScreen(dx: CGFloat, dy: CGFloat) {
        cancelCameraAnimation()
        // One assignment: every `camera` write is a full layer pass.
        camera = Camera(
            origin: CGPoint(
                x: camera.origin.x - dx / camera.scale, y: camera.origin.y - dy / camera.scale),
            scale: camera.scale)
    }

    /// Zooms keeping the model point under `screenAnchor` fixed on screen.
    public func zoom(scale newScale: CGFloat, around screenAnchor: CGPoint) {
        cancelCameraAnimation()
        camera = camera.zoomed(to: newScale, around: screenAnchor)
    }

    /// Snaps to the next (or previous) F-CAN-2 zoom stop around the
    /// viewport center. Zooming in accepts the `=` character as ⌘+ (US
    /// layouts send it unshifted). Repeated presses step from where the
    /// running animation is headed, not from mid-flight.
    public func zoomStep(_ direction: ZoomDirection) {
        let current = cameraDestination.scale
        switch direction {
        case .closer:
            zoomToScale(Self.zoomSteps.first { $0 > current + 0.01 } ?? Self.zoomSteps.last!)
        case .farther:
            zoomToScale(Self.zoomSteps.last { $0 < current - 0.01 } ?? Self.zoomSteps.first!)
        }
    }

    public enum ZoomDirection {
        case closer
        case farther
    }

    /// Zooms to the given scale around the viewport center.
    public func zoomToScale(_ target: CGFloat) {
        moveCamera(
            to: cameraDestination.zoomed(
                to: target, around: CGPoint(x: bounds.midX, y: bounds.midY)),
            duration: CameraEasing.stepDuration)
    }

    /// Actual size (F-CAN-2: ⌘0).
    public func zoomToActualSize() {
        zoomToScale(1)
    }

    /// Zooms so the whole scene fits the viewport with padding
    /// (F-CAN-2: ⌘9, also ⌘*).
    public func zoomToFit(padding: CGFloat = 40, animated: Bool = false) {
        guard let content = contentBounds else { return }
        fit(content, padding: padding, animated: animated)
    }

    /// Zooms so the selection fills the viewport (F-CAN-2: ⌥⌘0).
    public func zoomToSelection(padding: CGFloat = 40, animated: Bool = false) {
        var content: CGRect = .null
        for id in selection {
            if let node = scene?.nodes[id] {
                content = content.union(node.frame)
            }
        }
        for drawing in board.selectedPlaced {
            content = content.union(drawing.frame)
        }
        guard !content.isNull else {
            zoomToFit(padding: padding, animated: animated)
            return
        }
        fit(content, padding: padding, animated: animated)
    }

    /// Everything there is to see, in model space; nil on a blank canvas.
    var contentBounds: CGRect? {
        guard let scene, !scene.nodes.isEmpty || !scene.drawings.isEmpty else { return nil }
        return scene.bounds
    }

    private func clampCameraScale() {
        camera.scale = min(max(camera.scale, 0.1), 4)
    }
}

extension CanvasView {
    /// The first look at a map: all of it, or, when that would be too small
    /// to read, its main topic in the middle.
    public func showOpeningView(mainTopic id: String?) {
        zoomToFit()
        guard camera.scale < 0.35, let id, let frame = scene?.nodes[id]?.frame else { return }
        let scale: CGFloat = 0.6
        camera = Camera(
            origin: CGPoint(x: frame.midX - bounds.midX / scale, y: frame.midY - bounds.midY / scale),
            scale: scale)
    }

    func fit(_ rect: CGRect, padding: CGFloat, animated: Bool) {
        let content = rect.insetBy(dx: -padding, dy: -padding)
        guard bounds.width > 1, bounds.height > 1, content.width > 0, content.height > 0 else {
            return
        }
        // The room under the tools along the top.
        let strip = min(topStrip, bounds.height / 2)
        let room = CGRect(x: 0, y: strip, width: bounds.width, height: bounds.height - strip)
        let scale = min(max(min(room.width / content.width, room.height / content.height), 0.1), 4)
        let target = Camera(
            origin: CGPoint(
                x: content.midX - room.midX / scale, y: content.midY - room.midY / scale),
            scale: scale)
        moveCamera(to: target, duration: animated ? CameraEasing.fitDuration : 0)
    }
}
