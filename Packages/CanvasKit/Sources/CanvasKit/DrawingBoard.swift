import AppKit
import MapCore
import MapRender
import QuartzCore

/// The hand-drawn half of the canvas (ADR-0049): tools, selection and
/// live gestures over the scene's drawings. Like the canvas itself it
/// never mutates the model — every finished gesture is one command
/// handed to `onCommand`.
@MainActor
public final class DrawingBoard: NSObject {
    weak var canvas: CanvasView?

    /// Performs one finished edit (one undo step).
    public var onCommand: ((MapCommand) -> Void)?
    /// Tool, selection or style changed: palettes re-read their state.
    public var onChange: (() -> Void)?

    // MARK: tool state

    public private(set) var tool: DrawTool = .select { didSet { askForMoves() } }
    /// A locked tool stays active after drawing one element.
    public private(set) var isToolLocked = false
    /// The look the next element starts with.
    public var style = DrawStyle()

    /// False while the document is read-only: the drawings are just looked at.
    public var isEditable: () -> Bool = { true }

    public func setTool(_ new: DrawTool, locked: Bool = false) {
        guard isEditable() || new == .select || new == .hand else { return }
        commitText()
        if canvas?.isEditing == true { canvas?.commitEditing() }
        tool = new
        isToolLocked = locked
        if new != .select {
            select([])
            canvas?.setSelection([])
        }
        canvas.map { $0.window?.invalidateCursorRects(for: $0) }
        cursor.set()
        onChange?()
    }

    var cursor: NSCursor {
        switch tool {
        case .select: .arrow
        case .hand: .openHand
        case .text: .iBeam
        case .eraser: .disappearingItem
        case .shape, .line, .arrow, .pen: .crosshair
        }
    }

    // MARK: elements

    /// The committed elements, back to front.
    public private(set) var elements: [DrawElement] = []
    /// The elements as a live gesture shows them; nil between gestures.
    var working: [DrawElement]?
    var current: [DrawElement] { working ?? elements }
    var placed: [PlacedDrawing] = []
    private var memory = DrawingPlacement.Memory()
    /// Decoded pictures by asset, handed over with the scene.
    private var pictures: [String: CGImage] = [:]
    public private(set) var selection: Set<String> = []

    var gesture: DrawGesture? {
        didSet { askForMoves() }
    }
    var guides: [DrawingGeometry.Guide] = []
    /// What a line end would attach to if released now.
    var attachTarget: CGRect?
    var erasing: Set<String> = []
    let textEditor = DrawingTextEditor()
    var lastFlags: NSEvent.ModifierFlags = []
    var lastView: CGPoint?
    var spokenElements: [DrawingAccessibilityElement]?
    /// Between the pointer and the exact point a grabbed handle stands for.
    var grabOffset = CGPoint.zero
    /// ⇧/⌘-clicking a selected element deselects it — on release, so the
    /// same press can still start a drag.
    var deselectsOnRelease = false

    /// Called by the canvas after every scene or model change.
    func sceneDidChange() {
        if gesture == nil { working = nil }
        elements = canvas?.scene?.drawingElements ?? []
        pictures = canvas?.scene?.pictures ?? [:]
        let valid = selection.intersection(elements.map(\.id))
        if gesture == nil, valid != selection {
            selection = valid
            onChange?()
        }
        refresh()
        spokenElements = nil
        textEditor.sceneDidChange()
    }

    public func select(_ ids: Set<String>) {
        let all = current.expandingGroups(ids)
        guard all != selection else { return }
        selection = all
        if !all.isEmpty, let canvas {
            canvas.setSelection([])
            canvas.clearRelationSelection()
        }
        updateChrome()
        onChange?()
        announceSelection()
    }

    public func selectAll() {
        select(Set(elements.filter { !$0.isLocked }.map(\.id)))
    }

    /// The selection plus what its frames hold: what a copy takes along.
    public var selectedWithContents: [DrawElement] {
        let ids = current.includingFrameContents(selection)
        return current.filter { ids.contains($0.id) }
    }

    /// The element whose words ⏎ and Draw ▸ Edit Text open.
    public var labelled: DrawElement? {
        selected.first(where: \.kind.holdsText) ?? selected.first(where: \.kind.takesLabel)
    }

    public var selected: [DrawElement] { current.filter { selection.contains($0.id) } }

    func placedDrawing(_ id: String) -> PlacedDrawing? { placed.first { $0.element.id == id } }

    // MARK: committing

    /// Stores `new` as one undo step. Attached lines also store where they
    /// currently run, so losing a target never makes one jump.
    func commit(_ new: [DrawElement], name: String) {
        working = nil
        var stored = new
        let resolved = Dictionary(
            place(new).map { ($0.element.id, $0.element) }, uniquingKeysWith: { first, _ in first })
        for index in stored.indices where stored[index].start != nil || stored[index].end != nil {
            if let points = resolved[stored[index].id]?.points { stored[index].setPoints(points) }
        }
        guard stored != elements else {
            refresh()
            return
        }
        elements = stored
        refresh()
        onCommand?(.setDrawings(stored.isEmpty ? nil : stored, name: name))
        // A host that refused the edit (a locked document) keeps its scene.
        if elements != canvas?.scene?.drawingElements { sceneDidChange() }
    }

    func edit(_ name: String, _ change: (inout DrawElement) -> Void) {
        guard !selection.isEmpty else { return }
        var new = elements
        for index in new.indices where selection.contains(new[index].id) { change(&new[index]) }
        commit(new, name: name)
    }

    // MARK: editing commands

    /// Changes the look of the selection and of what is drawn next.
    public func restyle(_ change: (inout DrawStyle) -> Void) {
        change(&style)
        // The next element may be a line, which is nothing but its stroke.
        if !style.hasStroke { style.stroke = "ink" }
        textEditor.restyle(change)
        edit("Change Style") { element in
            let old = element.style
            change(&element.style)
            element.staySeen()
            // Only bigger words need room; a new color must not move anything.
            if element.kind == .text || old.font != element.style.font || old.fontSize != element.style.fontSize {
                SketchText.fit(&element)
            }
        }
        onChange?()
    }

    /// The style palettes show: the selection's, else the next element's.
    public var shownStyle: DrawStyle { textEditor.editedStyle ?? selected.first?.style ?? style }

    /// What the shown style applies to: the selection, else the tool.
    public var shownKinds: Set<DrawElement.Kind> {
        if !selection.isEmpty { return Set(selected.map(\.kind)) }
        if textEditor.isEditing { return [.text] }
        switch tool {
        case .shape(let kind): return [kind]
        case .line: return [.line]
        case .arrow: return [.arrow]
        case .pen: return [.pen]
        case .text: return [.text]
        case .select, .hand, .eraser: return []
        }
    }

    public func convert(to kind: DrawElement.Kind) {
        let shapes = DrawElement.Kind.interchangeable
        guard shapes.contains(kind) else { return }
        edit("Change Shape") { element in
            guard shapes.contains(element.kind) else { return }
            element.kind = kind
            if kind == .note, element.style.fill == nil { element.style.fill = "yellow" }
            SketchText.fit(&element)
        }
        onChange?()
    }

    /// Selects one element and brings it into view (a search hit).
    public func show(_ id: String) {
        select([id])
        if let frame = placedDrawing(id)?.frame { canvas?.reveal(frame) }
    }

    public func deleteSelection() { delete(selection, name: "Delete Drawing") }

    func delete(_ ids: Set<String>, name: String) {
        guard !ids.isEmpty else { return }
        var kept = elements.filter { !ids.contains($0.id) || $0.isLocked }
        for index in kept.indices {
            // The arrow stays where it was, just no longer attached.
            let isLoose =
                kept[index].start.map { ids.contains($0.target) } ?? false
                || kept[index].end.map { ids.contains($0.target) } ?? false
            guard isLoose else { continue }
            if let points = placedDrawing(kept[index].id)?.element.points { kept[index].setPoints(points) }
            if kept[index].start.map({ ids.contains($0.target) }) == true { kept[index].start = nil }
            if kept[index].end.map({ ids.contains($0.target) }) == true { kept[index].end = nil }
        }
        commit(kept, name: name)
        select([])
    }

    public func duplicateSelection() {
        insert(elements.copies(of: elements.includingFrameContents(selection), x: 24, y: 24), name: "Duplicate Drawing")
    }

    /// Adds `new` on top and selects it.
    public func insert(_ new: [DrawElement], name: String) {
        guard !new.isEmpty else { return }
        commit(elements + new, name: name)
        select(Set(new.map(\.id)))
    }

    public func reorder(_ move: [DrawElement].ZMove) {
        commit(elements.reordered(selection, move), name: "Arrange Drawing")
    }

    public func group() {
        guard selection.count > 1 else { return }
        let id = UUID().uuidString
        edit("Group Drawings") { $0.group = id }
        onChange?()
    }

    public func ungroup() {
        edit("Ungroup Drawings") { $0.group = nil }
        onChange?()
    }

    public func lockSelection() {
        edit("Lock Drawing") { $0.locked = true }
        select([])
    }

    public func unlockAll() {
        var new = elements
        for index in new.indices { new[index].locked = nil }
        commit(new, name: "Unlock Drawings")
    }

    public func nudge(x: Double, y: Double) {
        let ids = elements.includingFrameContents(selection)
        commit(moved(elements, ids, x: x, y: y), name: "Move Drawing")
    }

    /// `ids` shifted; a line moved without its target lets go of it.
    func moved(_ source: [DrawElement], _ ids: Set<String>, x: Double, y: Double) -> [DrawElement] {
        source.map { element in
            guard ids.contains(element.id) else { return element }
            var copy = element
            if copy.kind.isLinear {
                let loose = [copy.start, copy.end].compactMap { $0?.target }.contains { !ids.contains($0) }
                if loose, let points = placedAtRest[copy.id] { copy.setPoints(points) }
                if copy.start.map({ !ids.contains($0.target) }) == true { copy.start = nil }
                if copy.end.map({ !ids.contains($0.target) }) == true { copy.end = nil }
            }
            copy.translate(x: x, y: y)
            return copy
        }
    }

    /// Where attached lines run before the gesture began.
    private var placedAtRest: [String: [ModelOffset]] {
        Dictionary(
            place(elements).compactMap { drawing in drawing.element.points.map { (drawing.element.id, $0) } },
            uniquingKeysWith: { first, _ in first })
    }

    // MARK: text

    public var isEditingText: Bool { textEditor.isEditing }
    public func commitText() { textEditor.commit() }

    /// Opens the label of `id` for typing.
    public func editText(of id: String) {
        guard isEditable(), let element = current.first(where: { $0.id == id }), element.kind.takesLabel
        else { return }
        textEditor.begin(element, isNew: false)
    }

    // MARK: layers

    let behind = CALayer()
    let front = CALayer()
    private let chrome = DrawingChrome()
    var layers: [String: DrawingLayer] = [:]
    private var sharpenTask: Task<Void, Never>?

    func attach(to canvas: CanvasView) {
        self.canvas = canvas
        textEditor.board = self
        for (layer, z) in [(behind, -1.0), (front, 1.5), (chrome.root, 3.5)] {
            layer.zPosition = CGFloat(z)
            layer.anchorPoint = .zero
            canvas.layerTree.content.addSublayer(layer)
        }
    }

    func place(_ elements: [DrawElement]) -> [PlacedDrawing] {
        let shift = canvas?.layerTree.dragShift
        return DrawingPlacement.place(
            elements, remembering: &memory, pictures: { [pictures] in pictures[$0] },
            nodeFrames: { [weak canvas] id in
                guard let frame = canvas?.scene?.nodes[id]?.frame else { return nil }
                let offset = shift?.offset(id) ?? .zero
                return frame.offsetBy(dx: offset.x, dy: offset.y)
            })
    }

    /// True when a dragged mind-map node can move an arrow.
    var hasAttachments: Bool { elements.contains { $0.start != nil || $0.end != nil } }

    /// Re-places every element and updates only the layers that changed.
    func refresh() {
        guard let canvas else { return }
        placed = place(current)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let variant = canvas.scene?.variant ?? canvas.effectiveVariant
        var stale = Set(layers.keys)
        for (index, drawing) in placed.enumerated() {
            let id = drawing.element.id
            stale.remove(id)
            let layer = layers[id] ?? DrawingLayer()
            layers[id] = layer
            layer.show(
                drawing, variant: variant, contentsScale: labelScale,
                hidesLabel: textEditor.elementID == id)
            if erasing.contains(id) { layer.opacity = 0.2 }
            layer.zPosition = CGFloat(index)
            let parent = drawing.element.liesBehindMap ? behind : front
            if layer.superlayer !== parent { parent.addSublayer(layer) }
        }
        for id in stale { layers.removeValue(forKey: id)?.removeFromSuperlayer() }
        cameraDidChange()
    }

    var labelScale: CGFloat {
        guard let canvas else { return 2 }
        return max(canvas.backingScale * canvas.camera.scale, 1)
    }

    /// Pan and zoom move two container layers; labels sharpen once the
    /// zoom has settled.
    func cameraDidChange() {
        guard let canvas else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let camera = canvas.camera
        let transform = CATransform3DMakeAffineTransform(
            CGAffineTransform(scaleX: camera.scale, y: camera.scale))
        let origin = camera.screenPoint(for: .zero)
        for layer in [behind, front] {
            layer.transform = transform
            layer.position = origin
        }
        let visible = camera.visibleRect(viewportSize: canvas.bounds.size)
        for drawing in placed {
            layers[drawing.element.id]?.isHidden = !drawing.paintBounds.intersects(visible)
        }
        CATransaction.commit()
        updateChrome()
        textEditor.syncPosition()
        sharpenTask?.cancel()
        guard !layers.isEmpty else { return }
        sharpenTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in self.layers.values where !layer.isHidden { layer.sharpen(to: self.labelScale) }
            CATransaction.commit()
        }
    }

    // MARK: chrome

    /// Selected drawings with their live placement.
    var selectedPlaced: [PlacedDrawing] { placed.filter { selection.contains($0.element.id) } }

    /// The four "add a connected shape" dots around a single shape.
    var connectors: [(side: CGPoint, at: CGPoint)] {
        guard tool == .select, gesture == nil, !textEditor.isEditing, let canvas,
            selection.count == 1, let only = selectedPlaced.first, only.element.kind.isShape
        else { return [] }
        let gap = 22 / canvas.camera.scale
        let frame = only.frame
        return [
            (CGPoint(x: 0, y: -1), CGPoint(x: frame.midX, y: frame.minY - gap)),
            (CGPoint(x: 1, y: 0), CGPoint(x: frame.maxX + gap, y: frame.midY)),
            (
                CGPoint(x: 0, y: 1),
                CGPoint(x: frame.midX, y: max(frame.maxY, only.labelBounds?.maxY ?? frame.maxY) + gap)
            ),
            (CGPoint(x: -1, y: 0), CGPoint(x: frame.minX - gap, y: frame.midY)),
        ]
    }

    func updateChrome() {
        guard let canvas else { return }
        let selected = selectedPlaced
        chrome.update(
            DrawingChrome.State(
                outlines: selected.map { ($0.route == nil ? $0.element.frame : $0.frame, $0.element.angle ?? 0) },
                box: selected.count > 1 ? DrawingGeometry.bounds(of: selected) : nil,
                showsOutlines: outlinesEach(selected),
                handles: gesture == nil && !textEditor.isEditing
                    ? DrawingGeometry.handles(for: selected) : [],
                connectors: connectors.map(\.at),
                guides: guides,
                attachTarget: attachTarget),
            camera: canvas.camera, color: canvas.selectionColor)
    }
}

extension DrawingBoard {
    /// Whether each selected drawing gets an outline. A lone line shows its
    /// ends instead, and all of a large diagram just the frame around it:
    /// outlines there would be a mesh that says nothing more.
    func outlinesEach(_ selected: [PlacedDrawing]) -> Bool {
        if selected.count == 1 { return !selected[0].element.kind.isLinear }
        return selected.count <= 60 || selected.count < elements.filter { !$0.isLocked }.count
    }
}

extension DrawingBoard {
    /// Shows the shape being typed in at the size its words need; nothing
    /// is stored until they are committed.
    func preview(_ typed: DrawElement) {
        guard gesture == nil, let shown = current.first(where: { $0.id == typed.id }),
            shown.frame != typed.frame
        else { return }
        working = elements.map { element in
            guard element.id == typed.id else { return element }
            var new = element
            (new.x, new.y) = (typed.x, typed.y)
            (new.width, new.height) = (typed.width, typed.height)
            return new
        }
        refresh()
    }

    /// Gives the selection the look of `source`, and what is drawn next.
    public func adoptLook(of source: DrawElement) {
        style = source.style
        if !style.hasStroke { style.stroke = "ink" }
        edit("Paste Style") { element in
            element.adoptLook(of: source)
            element.staySeen()
            SketchText.fit(&element)
        }
        onChange?()
    }
}
