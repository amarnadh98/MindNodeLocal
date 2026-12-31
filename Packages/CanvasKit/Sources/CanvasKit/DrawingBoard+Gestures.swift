import AppKit
import MapCore
import MapRender

/// The gesture in progress on the drawing board. Points are model space.
enum DrawGesture {
    case pan(last: CGPoint)
    case erase(last: CGPoint)
    case pen(DrawElement)
    case create(DrawElement, start: CGPoint)
    /// Drawing a new line or arrow from `start`.
    case line(DrawElement, start: CGPoint)
    /// `pressed`: the element that was clicked, selected alone if the
    /// click never becomes a drag.
    case move(ids: Set<String>, base: [DrawElement], start: CGPoint, pressed: String, began: Bool)
    case resize(x: Int, y: Int, box: CGRect, ids: Set<String>)
    case point(DrawElement, index: Int)
    case turn(ids: Set<String>, center: CGPoint, start: CGPoint, angle: CGFloat)
    /// From a connector dot: a click adds a linked shape, a drag an arrow.
    case connect(from: DrawElement, side: CGPoint, start: CGPoint, arrow: DrawElement)
}

extension DrawingBoard {
    // MARK: mouse

    /// The board's first refusal on a click: any drawing tool, then the
    /// selection's handles, then ink lying on top of the mind map.
    func mouseDown(at view: CGPoint, with event: NSEvent) -> Bool {
        askForMoves()
        guard let canvas, isEditable() else { return false }
        commitText()
        let point = canvas.camera.modelPoint(for: view)
        lastFlags = event.modifierFlags
        switch tool {
        case .select:
            // A line's bend dot sits right where its label goes.
            if event.clickCount == 2, selection.count == 1, let line = selected.first, line.kind.isLinear,
                hit(point, front: true)?.element.id == line.id
            {
                editText(of: line.id)
                return true
            }
            if let hit = handle(at: view) {
                begin(hit, at: point)
                return true
            }
            if let dot = connectors.first(where: { near(canvas.camera.screenPoint(for: $0.at), view, 10) }),
                let from = selected.first
            {
                gesture = .connect(from: from, side: dot.side, start: point, arrow: linkArrow(from: from))
                return true
            }
            guard canvas.addHandle(at: view) == nil else { return false }
            return press(front: true, at: point, with: event)
        case .hand:
            gesture = .pan(last: view)
            NSCursor.closedHand.set()
        case .eraser:
            gesture = .erase(last: point)
            erase(from: point, to: point)
        case .pen:
            var element = DrawElement(kind: .pen, style: style)
            element.setPoints([offset(point)])
            gesture = .pen(element)
        case .text:
            placeText(at: point)
        case .shape(let kind):
            var element = DrawElement(kind: kind, x: point.x, y: point.y, style: style)
            if kind == .note, element.style.fill == nil { element.style.fill = "yellow" }
            if kind == .frame {
                element.style.align = .left
                element.style.dash = .dashed
                element.style.fill = nil
            }
            gesture = .create(element, start: point)
        case .line, .arrow:
            var element = DrawElement(kind: tool == .line ? .line : .arrow, style: style)
            if tool == .line { element.style.endHead = .none }
            element.style.fill = nil
            element.setPoints([offset(point), offset(point)])
            element.start = binding(at: point, excluding: element.id)?.binding
            gesture = .line(element, start: point)
        }
        return true
    }

    /// After every mind-map hit test missed: shapes behind the map.
    func mouseDownBehind(at view: CGPoint, with event: NSEvent) -> Bool {
        guard tool == .select, isEditable(), let canvas else { return false }
        let point = canvas.camera.modelPoint(for: view)
        if press(front: false, at: point, with: event) { return true }
        // On a page with no mind map a double-click starts writing.
        if event.clickCount == 2, canvas.scene?.nodes.isEmpty != false {
            placeText(at: point)
            return true
        }
        return false
    }

    private func press(front: Bool, at point: CGPoint, with event: NSEvent) -> Bool {
        guard let hit = hit(point, front: front) else { return false }
        let id = hit.element.id
        if event.clickCount == 2, hit.element.kind.takesLabel {
            select([id])
            editText(of: id)
            return true
        }
        if !event.modifierFlags.isDisjoint(with: [.shift, .command]) {
            deselectsOnRelease = selection.contains(id)
            select(selection.union([id]))
        } else {
            deselectsOnRelease = false
            if !selection.contains(id) { select([id]) }
        }
        gesture = .move(ids: selection, base: elements, start: point, pressed: id, began: false)
        return true
    }

    func mouseDragged(to view: CGPoint, flags: NSEvent.ModifierFlags) -> Bool {
        guard let canvas, let gesture else { return false }
        lastFlags = flags
        lastView = view
        let point = canvas.camera.modelPoint(for: view)
        let shift = flags.contains(.shift)
        let option = flags.contains(.option)
        let free = flags.contains(.command)
        switch gesture {
        case .pan(let last):
            canvas.panByScreen(dx: view.x - last.x, dy: view.y - last.y)
            self.gesture = .pan(last: view)
            return true
        case .erase(let last):
            erase(from: last, to: point)
            self.gesture = .erase(last: point)
        case .pen:
            ink(along: [view])
            return true
        case .create(var element, let start):
            let rect = DrawingGeometry.created(from: start, to: point, square: shift, centered: option)
            element.x = rect.minX
            element.y = rect.minY
            element.width = rect.width
            element.height = rect.height
            self.gesture = .create(element, start: start)
            working = elements.adding(element)
        case .line(var element, let start):
            aim(&element, end: 1, at: shift ? DrawingGeometry.constrained(point, from: start) : point, free: free)
            self.gesture = .line(element, start: start)
            working = elements + [element]
        case .move(let ids, let base, let start, let pressed, let began):
            guard began || hypot(point.x - start.x, point.y - start.y) * canvas.camera.scale > 3 else {
                return true
            }
            drag(ids: ids, base: base, start: start, pressed: pressed, began: began, to: point, flags: flags)
        case .resize(let x, let y, let box, let ids):
            resize(
                x: x, y: y, box: box, ids: ids,
                to: CGPoint(x: point.x - grabOffset.x, y: point.y - grabOffset.y), proportional: shift,
                centered: option)
        case .turn(let ids, let center, let start, let angle):
            let turn = DrawingGeometry.turned(
                from: start, to: point, around: center, angle: angle, steps: shift, free: free)
            working = rotated(elements, ids, by: turn, around: center)
        case .point(var element, let index):
            let points = element.cgPoints
            let neighbour = points[index == 0 ? 1 : index - 1]
            aim(
                &element, end: index,
                at: shift ? DrawingGeometry.constrained(point, from: neighbour) : point, free: free)
            self.gesture = .point(element, index: index)
            working = elements.map { $0.id == element.id ? element : $0 }
        case .connect(let from, let side, let start, var arrow):
            guard hypot(point.x - start.x, point.y - start.y) * canvas.camera.scale > 4 else { return true }
            arrow.setPoints([offset(CGPoint(x: from.frame.midX, y: from.frame.midY)), offset(point)])
            aim(&arrow, end: 1, at: point, free: free)
            self.gesture = .connect(from: from, side: side, start: start, arrow: arrow)
            working = elements + [arrow]
        }
        refresh()
        return true
    }

    func mouseUp() -> Bool {
        guard let canvas, let finished = gesture else { return false }
        let result = working
        gesture = nil
        guides = []
        attachTarget = nil
        let tiny = 4 / canvas.camera.scale
        switch finished {
        case .pan:
            cursor.set()
        case .erase:
            let ids = erasing
            erasing = []
            delete(ids, name: "Erase")
        case .pen(let element):
            commit(elements + [element], name: "Draw")
        case .create(var element, let start):
            if element.width < tiny, element.height < tiny {
                let size = Self.defaultSize(element.kind)
                element.x = start.x - size.width / 2
                element.y = start.y - size.height / 2
                element.width = size.width
                element.height = size.height
            }
            finishTool(adding: element)
        case .line(let element, _):
            let (width, height) = (element.width, element.height)
            if max(width, height) < tiny { working = nil } else { finishTool(adding: element) }
        case .move(_, _, _, let pressed, let began):
            if began, let result {
                commit(result, name: "Move Drawing")
            } else if deselectsOnRelease {
                select(selection.subtracting(elements.expandingGroups([pressed])))
            } else if lastFlags.isDisjoint(with: [.shift, .command]) {
                select([pressed])
            }
        case .resize:
            if let result { commit(result, name: "Resize Drawing") }
        case .turn:
            if let result { commit(result, name: "Rotate Drawing") }
        case .point:
            if let result { commit(result, name: "Reshape Line") }
        case .connect(let from, let side, _, let arrow):
            if result != nil {
                commit(elements + [arrow], name: "Connect")
                select([arrow.id])
            } else {
                addLinkedShape(from: from, side: side, arrow: arrow)
            }
        }
        refresh()
        onChange?()
        return true
    }

    /// ⇧/⌥/⌘ changed mid-drag: re-run the last move with the new keys.
    func flagsChanged(_ flags: NSEvent.ModifierFlags) {
        guard gesture != nil, let lastView, flags != lastFlags else { return }
        _ = mouseDragged(to: lastView, flags: flags)
    }

    func cancelGesture() {
        gesture = nil
        working = nil
        guides = []
        attachTarget = nil
        erasing = []
        refresh()
    }

    // MARK: marquee

    /// Every unlocked drawing fully inside `rect`; lines need only touch.
    func ids(in rect: CGRect) -> Set<String> {
        elements.expandingGroups(
            Set(
                placed.filter { !$0.element.isLocked && rect.contains($0.frame) }.map(\.element.id)))
    }

    // MARK: keyboard

    /// Keys the board owns while the canvas has focus.
    func handlesKey(_ event: NSEvent) -> Bool {
        guard let canvas, !canvas.isEditing, !textEditor.isEditing else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53, modifiers.isEmpty {
            return gesture != nil || tool != .select || !selection.isEmpty
        }
        guard !selection.isEmpty else { return false }
        switch event.keyCode {
        case 36, 76, 51, 117: return modifiers.isEmpty
        case 123...126:
            switch modifiers {
            case [], .shift: return true
            case .command: return canAddLinked
            case .option: return selection.count == 1
            default: return false
            }
        default: return false
        }
    }

    func keyDown(with event: NSEvent) -> Bool {
        guard let canvas else { return false }
        if handlesKey(event) {
            switch event.keyCode {
            case 53:
                if gesture != nil { cancelGesture() } else if tool != .select { setTool(.select) } else { select([]) }
            case 36, 76:
                if let only = labelled { editText(of: only.id) }
            case 51, 117: deleteSelection()
            case let code where !event.modifierFlags.isDisjoint(with: [.command, .option]):
                guard let side = Side(keyCode: code) else { break }
                if event.modifierFlags.contains(.command) { addLinked(side) } else { step(to: side) }
            default:
                let step: Double = event.modifierFlags.contains(.shift) ? 10 : 1
                let steps: [UInt16: (Double, Double)] = [
                    123: (-step, 0), 124: (step, 0), 125: (0, step), 126: (0, -step),
                ]
                if let (x, y) = steps[event.keyCode] { nudge(x: x, y: y) }
            }
            return true
        }
        guard gesture == nil, canvas.selection.isEmpty, canvas.pendingConnectionSource == nil,
            event.modifierFlags.isDisjoint(with: [.command, .option, .control]),
            let key = event.charactersIgnoringModifiers?.lowercased(),
            let tool = DrawTool.tool(forKey: key)
        else { return false }
        // ⇧ keeps the tool for several elements in a row.
        setTool(tool, locked: event.modifierFlags.contains(.shift))
        return true
    }

    // MARK: hover

    /// The cursor for a pointer resting at `view`; nil = nothing special.
    func hoverCursor(at view: CGPoint) -> NSCursor? {
        guard tool == .select else { return cursor }
        if let canvas, connectors.contains(where: { near(canvas.camera.screenPoint(for: $0.at), view, 10) }) {
            return .pointingHand
        }
        switch handle(at: view)?.handle {
        case .turn: return .openHand
        case .box(var x, var y):
            if let angle = selected.first?.angle, selection.count == 1 {
                // The side it points at now, to the nearest eighth.
                let now = ((atan2(Double(y), Double(x)) + angle) / (.pi / 4)).rounded() * (.pi / 4)
                (x, y) = (Int(cos(now).rounded()), Int(sin(now).rounded()))
            }
            let position: NSCursor.FrameResizePosition =
                switch (x, y) {
                case (-1, -1): .topLeft
                case (0, -1): .top
                case (1, -1): .topRight
                case (-1, 0): .left
                case (1, 0): .right
                case (-1, 1): .bottomLeft
                case (0, 1): .bottom
                default: .bottomRight
                }
            return .frameResize(position: position, directions: .all)
        case .point, .bend: return .crosshair
        case nil: return nil
        }
    }

    // MARK: pieces

    func offset(_ point: CGPoint) -> ModelOffset { ModelOffset(x: point.x, y: point.y) }

    private func near(_ one: CGPoint, _ other: CGPoint, _ distance: CGFloat) -> Bool {
        hypot(one.x - other.x, one.y - other.y) <= distance
    }

    private var slop: CGFloat { 6 / (canvas?.camera.scale ?? 1) }

    private var nodeFrames: [CGRect] { canvas?.scene?.nodes.values.map(\.frame) ?? [] }

    func hit(_ point: CGPoint, front: Bool) -> PlacedDrawing? {
        guard !placed.isEmpty else { return nil }
        return DrawingGeometry.hit(point, in: placed, front: front, slop: slop, nodeFrames: nodeFrames)
    }

    private func handle(at view: CGPoint) -> (handle: DrawHandle, at: CGPoint)? {
        guard let canvas, !selection.isEmpty else { return nil }
        let selected = selectedPlaced.filter { !$0.element.isLocked }
        let padding: CGFloat = selected.count > 1 ? 10 : 4
        func distance(_ item: (handle: DrawHandle, at: CGPoint)) -> CGFloat {
            let grip = DrawingChrome.gripPoint(
                item.handle, item.at, padding: padding,
                angle: selected.count == 1 ? selected[0].element.angle ?? 0 : 0, camera: canvas.camera)
            return hypot(grip.x - view.x, grip.y - view.y)
        }
        return DrawingGeometry.handles(for: selected).filter { distance($0) <= 9 }
            .min { distance($0) < distance($1) }
    }

    private func begin(_ hit: (handle: DrawHandle, at: CGPoint), at point: CGPoint) {
        switch hit.handle {
        case .box(let x, let y):
            guard let box = DrawingGeometry.frame(of: selectedPlaced)?.box else { return }
            grabOffset = CGPoint(x: point.x - hit.at.x, y: point.y - hit.at.y)
            gesture = .resize(x: x, y: y, box: box, ids: selection)
        case .turn:
            guard let box = DrawingGeometry.frame(of: selectedPlaced)?.box else { return }
            let angle = selectedPlaced.count == 1 ? selectedPlaced[0].element.angle ?? 0 : 0
            gesture = .turn(
                ids: selection, center: CGPoint(x: box.midX, y: box.midY), start: point, angle: angle)
        case .point(let index):
            guard let element = selectedPlaced.first?.element else { return }
            gesture = .point(element, index: index)
        case .bend(let after):
            guard var element = selectedPlaced.first?.element, var points = element.points else { return }
            points.insert(offset(point), at: after + 1)
            element.setPoints(points)
            gesture = .point(element, index: after + 1)
        }
    }

    /// Moves one end of a line, attaching it to whatever lies under it.
    private func aim(_ element: inout DrawElement, end index: Int, at point: CGPoint, free: Bool) {
        guard var points = element.points, points.indices.contains(index) else { return }
        points[index] = offset(point)
        element.setPoints(points)
        let isStart = index == 0
        guard isStart || index == points.count - 1 else { return }
        let other = isStart ? element.end?.target : element.start?.target
        var found = free ? nil : binding(at: point, excluding: element.id)
        if found?.binding.target == other { found = nil }
        attachTarget = found?.frame
        if isStart { element.start = found?.binding } else { element.end = found?.binding }
    }

    /// The smallest shape or mind-map node a line end at `point` attaches to.
    private func binding(at point: CGPoint, excluding id: String) -> (binding: DrawBinding, frame: CGRect)? {
        var targets: [(id: String, frame: CGRect)] =
            placed.filter {
                $0.element.id != id && $0.element.kind.holdsText
                    && DrawingGeometry.touches($0, point, slop: slop, in: placed, nodeFrames: nodeFrames)
            }.map { ($0.element.id, $0.element.frame) }
        if let canvas, let node = canvas.nodeID(at: canvas.camera.screenPoint(for: point)),
            let frame = canvas.scene?.nodes[node]?.frame
        {
            targets.append((node, frame))
        }
        let smallest = targets.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        guard let target = smallest, target.frame.width > 0, target.frame.height > 0 else { return nil }
        // A turned shape is measured upright, so the spot turns with it.
        let turn = placed.first { $0.element.id == target.id }?.turn ?? .identity
        let point = point.applying(turn.inverted())
        // Near the middle means the middle.
        func settle(_ part: CGFloat) -> Double {
            (0.3...0.7).contains(part) ? 0.5 : Double(min(max(part, 0), 1))
        }
        return (
            DrawBinding(
                target: target.id, fx: settle((point.x - target.frame.minX) / target.frame.width),
                fy: settle((point.y - target.frame.minY) / target.frame.height)),
            target.frame
        )
    }

    private func drag(
        ids: Set<String>, base: [DrawElement], start: CGPoint, pressed: String, began: Bool,
        to point: CGPoint, flags: NSEvent.ModifierFlags
    ) {
        guard let canvas else { return }
        var (ids, base, pressed) = (ids, base, pressed)
        if !began { ids = base.includingFrameContents(ids) }
        if !began, flags.contains(.option) {
            let copies = base.copies(of: ids, x: 0, y: 0)
            base += copies
            ids = Set(copies.map(\.id))
            pressed = copies.first?.id ?? pressed
            working = base
            select(ids)
        }
        var delta = CGPoint(x: point.x - start.x, y: point.y - start.y)
        if flags.contains(.shift) {
            if abs(delta.x) > abs(delta.y) { delta.y = 0 } else { delta.x = 0 }
        }
        guides = []
        let boxes = base.filter { ids.contains($0.id) && !$0.kind.isLinear }.map(\.bounds)
        if !flags.contains(.command), let first = boxes.first {
            let visible = canvas.camera.visibleRect(viewportSize: canvas.bounds.size)
            let others =
                base.filter { !ids.contains($0.id) && $0.kind.holdsText }.map(\.bounds) + nodeFrames
            let snapped = DrawingGeometry.snap(
                boxes.dropFirst().reduce(first) { $0.union($1) }.offsetBy(dx: delta.x, dy: delta.y),
                to: others.filter(visible.intersects), within: 5 / canvas.camera.scale)
            delta.x += snapped.offset.x
            delta.y += snapped.offset.y
            guides = snapped.guides
        }
        working = moved(base, ids, x: delta.x, y: delta.y)
        gesture = .move(ids: ids, base: base, start: start, pressed: pressed, began: true)
    }

    private func resize(
        x: Int, y: Int, box: CGRect, ids: Set<String>, to point: CGPoint, proportional: Bool,
        centered: Bool
    ) {
        let keepsShape =
            ids.count > 1 || elements.contains { ids.contains($0.id) && ($0.kind == .text || $0.kind == .image) }
        let turn = ids.count == 1 ? elements.first { ids.contains($0.id) }?.turn : nil
        let target = DrawingGeometry.resized(
            box, x: x, y: y, to: turn.map { point.applying($0.inverted()) } ?? point,
            proportional: proportional || keepsShape, centered: centered)
        working = elements.map { element in
            guard ids.contains(element.id) else { return element }
            var copy = element
            copy.remap(
                fromX: box.minX, fromY: box.minY, fromWidth: box.width, fromHeight: box.height,
                toX: target.minX, toY: target.minY, toWidth: target.width, toHeight: target.height)
            if copy.kind == .text {
                SketchText.fit(&copy)
            } else if ids.count == 1 {
                // No smaller than its words; the side not dragged stays put.
                let wanted = copy.frame
                SketchText.fit(&copy)
                if x != 0, !centered {
                    let fixed = x > 0 ? box.minX : box.maxX
                    copy.x = wanted.midX >= fixed ? fixed : fixed - copy.width
                }
                if y != 0, !centered {
                    let fixed = y > 0 ? box.minY : box.maxY
                    copy.y = wanted.midY >= fixed ? fixed : fixed - copy.height
                }
            }
            // The new box was found upright, turned about the old middle.
            if let turn, copy.angle != nil {
                let middle = CGPoint(x: copy.frame.midX, y: copy.frame.midY).applying(turn)
                copy.x = middle.x - copy.width / 2
                copy.y = middle.y - copy.height / 2
            }
            return copy
        }
    }

    private func erase(from: CGPoint, to: CGPoint) {
        let length = hypot(to.x - from.x, to.y - from.y)
        let steps = max(Int(length / max(slop, 1)), 1)
        for step in 0...steps {
            let part = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
            guard let found = hit(point, front: true) ?? hit(point, front: false) else { continue }
            erasing.formUnion(elements.expandingGroups([found.element.id]))
        }
        refresh()
    }

    private func placeText(at point: CGPoint) {
        if let found = hit(point, front: true) ?? hit(point, front: false), found.element.kind.takesLabel {
            finishTool(adding: nil)
            select([found.element.id])
            editText(of: found.element.id)
            return
        }
        var element = DrawElement(kind: .text, x: point.x, y: point.y, style: style)
        element.style.align = .left
        element.style.fill = nil
        SketchText.fit(&element)
        element.y -= element.height / 2
        finishTool(adding: nil)
        textEditor.begin(element, isNew: true)
    }

    /// Adds the drawn element and hands the pointer back, unless locked.
    private func finishTool(adding element: DrawElement?) {
        if let element { commit(elements.adding(element), name: "Draw \(DrawTool.title(of: element.kind))") }
        guard !isToolLocked else { return }
        if tool != .select { setTool(.select) }
        if let element {
            select([element.id])
            // A frame is drawn to say what it holds.
            if element.kind == .frame { editText(of: element.id) }
        }
    }

    /// A click on a connector dot: the same shape again, linked and ready
    /// to be typed into, in the first free spot on that side.
    func addLinkedShape(from: DrawElement, side: CGPoint, arrow: DrawElement) {
        let reach: CGFloat = 90
        var next = from
        next.id = UUID().uuidString
        next.seed = Int.random(in: 1..<1_000_000)
        next.text = nil
        next.group = nil
        next.angle = nil
        if from.kind == .image {
            // A picture's neighbour is a plain box.
            next.kind = .rectangle
            next.asset = nil
        }
        // Only the first shape's words made it this tall; the new one has none.
        if SketchText.fills(from) { next.height = min(next.height, Self.defaultSize(next.kind).height) }
        next.translate(
            x: side.x * (from.frame.width + reach),
            y: from.frame.midY - next.frame.midY
                + side.y * ((from.frame.height + next.frame.height) / 2 + reach))
        // What surrounds the shape is not in the way.
        let taken =
            elements.filter { $0.kind.holdsText && $0.kind != .frame && !$0.frame.contains(from.frame) }
            .map(\.frame) + [from.frame] + nodeFrames
        let across = CGPoint(
            x: side.x == 0 ? from.frame.width + 40 : 0, y: side.y == 0 ? next.frame.height + 40 : 0)
        for _ in 0..<50 where taken.contains(where: { $0.intersects(next.frame) }) {
            next.translate(x: across.x, y: across.y)
        }
        var link = arrow
        link.end = DrawBinding(target: next.id)
        link.setPoints([
            offset(CGPoint(x: from.frame.midX, y: from.frame.midY)),
            offset(CGPoint(x: next.frame.midX, y: next.frame.midY)),
        ])
        commit(elements + [next, link], name: "Add Linked Shape")
        select([next.id])
        canvas?.reveal(next.frame)
        editText(of: next.id)
    }

    /// The size a plain click gives a new shape.
    static func defaultSize(_ kind: DrawElement.Kind) -> CGSize {
        switch kind {
        case .diamond: CGSize(width: 160, height: 110)
        case .cylinder: CGSize(width: 120, height: 120)
        case .person: CGSize(width: 90, height: 130)
        case .note: CGSize(width: 170, height: 150)
        case .cloud: CGSize(width: 180, height: 110)
        case .frame: CGSize(width: 360, height: 240)
        case .document: CGSize(width: 130, height: 110)
        default: CGSize(width: 160, height: 80)
        }
    }
}
