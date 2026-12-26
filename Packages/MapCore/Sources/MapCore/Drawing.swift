import CoreGraphics
import Foundation

/// A free-form element on the canvas (ADR-0049): the hand-drawn /
/// architecture-diagram half of a document, living beside the mind map in
/// one coordinate space. Coordinates are model space, y growing down.
public struct DrawElement: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        // Closed shapes: a frame, an optional fill and a centred label.
        case rectangle, ellipse, diamond, hexagon, parallelogram
        case cylinder, cloud, queue, document, person, note
        /// A titled boundary around other elements, which move with it.
        case frame
        /// A picture from the package's `assets/`, with an optional caption.
        case image
        // Strokes along `points`.
        case line, arrow, pen
        /// Bare text; its size follows its content.
        case text

        public var isLinear: Bool { self == .line || self == .arrow }
        public var isShape: Bool { !isLinear && self != .pen && self != .text }
        /// The shapes one can be turned into another.
        public static let interchangeable: [Kind] = [
            .rectangle, .ellipse, .diamond, .hexagon, .parallelogram, .cylinder, .queue, .cloud,
            .document, .person, .note,
        ]
        /// Has words of its own and can be the target of an arrow.
        public var holdsText: Bool { isShape || self == .text }
        /// Can be written on: everything but ink. A line's label sits on it.
        public var takesLabel: Bool { self != .pen }
        /// Keeps an angle of its own. A stroke's points turn instead, and a
        /// frame stays upright around what it holds.
        public var takesAngle: Bool { holdsText && self != .frame }
    }

    public var id: String
    public var kind: Kind
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    /// Absolute model-space points of a line, arrow or pen stroke.
    public var points: [ModelOffset]?
    public var text: String?
    public var style: DrawStyle
    /// Seeds the hand-drawn wobble, so an element never "re-rolls".
    public var seed: Int
    /// What a line's ends are attached to: a shape or a mind-map node.
    public var start: DrawBinding?
    public var end: DrawBinding?
    /// Elements sharing a group id select and move together.
    public var group: String?
    public var locked: Bool?
    /// The `assets/` filename of a picture.
    public var asset: String?
    /// The turn around the middle of its box, clockwise in radians.
    public var angle: Double?

    public init(
        id: String = UUID().uuidString, kind: Kind, x: Double = 0, y: Double = 0,
        width: Double = 0, height: Double = 0, points: [ModelOffset]? = nil, text: String? = nil,
        style: DrawStyle = DrawStyle(), seed: Int = Int.random(in: 1..<1_000_000),
        start: DrawBinding? = nil, end: DrawBinding? = nil, group: String? = nil,
        locked: Bool? = nil, asset: String? = nil, angle: Double? = nil
    ) {
        self.id = id
        self.kind = kind
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.points = points
        self.text = text
        self.style = style
        self.seed = seed
        self.start = start
        self.end = end
        self.group = group
        self.locked = locked
        self.asset = asset
        self.angle = angle
    }

    /// The upright box around the element as it is turned.
    public var bounds: CGRect {
        let box = CGRect(x: x, y: y, width: width, height: height)
        guard let angle, angle != 0 else { return box }
        let (across, down) = (abs(cos(angle)), abs(sin(angle)))
        let size = CGSize(width: width * across + height * down, height: width * down + height * across)
        return CGRect(
            x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width,
            height: size.height)
    }

    /// Turns the element around a point, which need not be its own middle.
    public mutating func rotate(by turn: Double, around center: CGPoint) {
        func turned(_ x: Double, _ y: Double) -> ModelOffset {
            let (dx, dy) = (x - center.x, y - center.y)
            return ModelOffset(
                x: center.x + dx * cos(turn) - dy * sin(turn), y: center.y + dx * sin(turn) + dy * cos(turn))
        }
        if let points {
            setPoints(points.map { turned($0.x, $0.y) })
            return
        }
        let middle = turned(x + width / 2, y + height / 2)
        x = middle.x - width / 2
        y = middle.y - height / 2
        guard kind.takesAngle else { return }
        let sum = ((angle ?? 0) + turn).remainder(dividingBy: 2 * .pi)
        angle = abs(sum) < 1e-6 ? nil : sum
    }

    public var isLocked: Bool { locked == true }

    /// Takes over the look of `other` as far as it applies: arrow heads and
    /// routes only pass between lines, fills only between shapes.
    public mutating func adoptLook(of other: DrawElement) {
        let own = style
        style = other.style
        if !(kind.isLinear && other.kind.isLinear) {
            style.startHead = own.startHead
            style.endHead = own.endHead
            style.route = own.route
        }
        if !(kind.isShape && other.kind.isShape) {
            style.fill = own.fill
            style.fillStyle = own.fillStyle
            style.rounded = own.rounded
        }
        if !other.kind.takesLabel {
            style.font = own.font
            style.fontSize = own.fontSize
            style.align = own.align
        }
    }

    public mutating func translate(x dx: Double, y dy: Double) {
        x += dx
        y += dy
        points = points?.map { ModelOffset(x: $0.x + dx, y: $0.y + dy) }
    }

    /// Replaces a stroke's points and re-derives its frame.
    public mutating func setPoints(_ new: [ModelOffset]) {
        points = new
        x = new.map(\.x).min() ?? x
        y = new.map(\.y).min() ?? y
        width = (new.map(\.x).max() ?? x) - x
        height = (new.map(\.y).max() ?? y) - y
    }

    /// Maps the element from one bounding box onto another (resizing a
    /// selection). Text scales its font instead of stretching.
    public mutating func remap(
        fromX: Double, fromY: Double, fromWidth: Double, fromHeight: Double,
        toX: Double, toY: Double, toWidth: Double, toHeight: Double
    ) {
        let scaleX = fromWidth > 0.01 ? toWidth / fromWidth : 1
        let scaleY = fromHeight > 0.01 ? toHeight / fromHeight : 1
        if let old = points {
            setPoints(
                old.map {
                    ModelOffset(x: toX + ($0.x - fromX) * scaleX, y: toY + ($0.y - fromY) * scaleY)
                })
            return
        }
        x = toX + (x - fromX) * scaleX
        y = toY + (y - fromY) * scaleY
        width *= scaleX
        height *= scaleY
        if kind == .text {
            style.fontSize = min(max(style.fontSize * scaleY, 6), 400)
        }
    }
}

/// Where a line's end is attached: `fx`/`fy` is the aimed-at spot inside
/// the target's frame (0…1); the visible end stops at the outline.
public struct DrawBinding: Codable, Sendable, Hashable {
    public var target: String
    public var fx: Double
    public var fy: Double

    public init(target: String, fx: Double = 0.5, fy: Double = 0.5) {
        self.target = target
        self.fx = fx
        self.fy = fy
    }
}

/// The look of a drawing element. Colors are palette names ("ink",
/// "red", …), resolved per light/dark appearance, or a literal `#RRGGBB`.
public struct DrawStyle: Codable, Sendable, Hashable {
    public enum FillStyle: String, Codable, Sendable, CaseIterable { case hachure, crossHatch, solid }
    public enum Dash: String, Codable, Sendable, CaseIterable { case solid, dashed, dotted }
    public enum Sloppiness: String, Codable, Sendable, CaseIterable { case clean, sketchy, wild }
    public enum Font: String, Codable, Sendable, CaseIterable { case hand, sans, serif, mono }
    public enum Align: String, Codable, Sendable, CaseIterable { case left, center, right }
    public enum Head: String, Codable, Sendable, CaseIterable { case none, arrow, triangle, dot, bar }
    public enum Route: String, Codable, Sendable, CaseIterable { case straight, curved, elbow }

    public var stroke: String
    /// Nil = transparent.
    public var fill: String?
    public var fillStyle: FillStyle
    public var strokeWidth: Double
    public var dash: Dash
    public var sloppiness: Sloppiness
    public var rounded: Bool
    public var opacity: Double
    public var font: Font
    public var fontSize: Double
    public var align: Align
    public var startHead: Head
    public var endHead: Head
    public var route: Route

    public init(
        stroke: String = "ink", fill: String? = nil, fillStyle: FillStyle = .hachure,
        strokeWidth: Double = 2, dash: Dash = .solid, sloppiness: Sloppiness = .sketchy,
        rounded: Bool = true, opacity: Double = 1, font: Font = .hand, fontSize: Double = 20,
        align: Align = .center, startHead: Head = .none, endHead: Head = .arrow,
        route: Route = .straight
    ) {
        self.stroke = stroke
        self.fill = fill
        self.fillStyle = fillStyle
        self.strokeWidth = strokeWidth
        self.dash = dash
        self.sloppiness = sloppiness
        self.rounded = rounded
        self.opacity = opacity
        self.font = font
        self.fontSize = fontSize
        self.align = align
        self.startHead = startHead
        self.endHead = endHead
        self.route = route
    }
}

/// Pure list edits on a z-ordered element array (first = furthest back).
extension Array where Element == DrawElement {
    /// `ids` plus every element grouped with one of them.
    public func expandingGroups(_ ids: Set<String>) -> Set<String> {
        let groups = Set(filter { ids.contains($0.id) }.compactMap(\.group))
        guard !groups.isEmpty else { return ids }
        return ids.union(filter { $0.group.map(groups.contains) ?? false }.map(\.id))
    }

    /// `ids` plus whatever lies fully inside the frames among them. A line
    /// comes along when nothing it is attached to stays behind.
    public func includingFrameContents(_ ids: Set<String>) -> Set<String> {
        let frames = filter { $0.kind == .frame && ids.contains($0.id) }
        guard !frames.isEmpty else { return ids }
        let inside = filter { element in
            !element.isLocked
                && frames.contains {
                    $0.bounds.contains(element.bounds)
                }
        }
        let shapes = expandingGroups(ids.union(inside.filter { !$0.kind.isLinear }.map(\.id)))
        let lines = inside.filter { line in
            line.kind.isLinear
                && [line.start, line.end].compactMap { $0?.target }.allSatisfy(shapes.contains)
        }
        return shapes.union(lines.map(\.id))
    }

    /// Adds a new element: on top, except that a frame goes behind what it
    /// surrounds (but in front of the frame around it).
    public func adding(_ element: DrawElement) -> [DrawElement] {
        guard element.kind == .frame else { return self + [element] }
        let around = lastIndex {
            $0.kind.isShape && $0.x <= element.x && $0.y <= element.y
                && $0.x + $0.width >= element.x + element.width
                && $0.y + $0.height >= element.y + element.height
        }
        var result = self
        result.insert(element, at: around.map { $0 + 1 } ?? 0)
        return result
    }

    /// Copies of `ids` with fresh ids, seeds, groups and re-pointed
    /// bindings (a binding to something not copied is dropped).
    public func copies(of ids: Set<String>, x dx: Double, y dy: Double) -> [DrawElement] {
        let originals = filter { ids.contains($0.id) }
        let fresh = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, UUID().uuidString) })
        var groups: [String: String] = [:]
        return originals.map { original in
            var copy = original
            copy.id = fresh[original.id] ?? UUID().uuidString
            copy.seed = Int.random(in: 1..<1_000_000)
            copy.locked = nil
            if let group = original.group {
                copy.group = groups[group] ?? UUID().uuidString
                groups[group] = copy.group
            }
            copy.start = original.start.flatMap { binding in
                fresh[binding.target].map { DrawBinding(target: $0, fx: binding.fx, fy: binding.fy) }
            }
            copy.end = original.end.flatMap { binding in
                fresh[binding.target].map { DrawBinding(target: $0, fx: binding.fx, fy: binding.fy) }
            }
            copy.translate(x: dx, y: dy)
            return copy
        }
    }

    public enum ZMove: Sendable { case front, forward, backward, back }

    public func reordered(_ ids: Set<String>, _ move: ZMove) -> [DrawElement] {
        let moving = filter { ids.contains($0.id) }
        var rest = filter { !ids.contains($0.id) }
        guard !moving.isEmpty else { return self }
        let slot: Int
        switch move {
        case .front: slot = rest.count
        case .back: slot = 0
        case .forward:
            // Past the first unselected element above the selection's top.
            let top = lastIndex { ids.contains($0.id) } ?? 0
            slot = Swift.min(self[...top].filter { !ids.contains($0.id) }.count + 1, rest.count)
        case .backward:
            let bottom = firstIndex { ids.contains($0.id) } ?? 0
            slot = Swift.max(self[..<bottom].filter { !ids.contains($0.id) }.count - 1, 0)
        }
        rest.insert(contentsOf: moving, at: slot)
        return rest
    }
}

extension DrawStyle {
    /// The `stroke` of a shape without an outline.
    public static let noStroke = "none"
    public var hasStroke: Bool { stroke != Self.noStroke }
}

extension DrawElement {
    /// Areas lie behind the mind map; lines, ink and words on top of it.
    public var liesBehindMap: Bool { kind.isShape || isFilledLoop }

    /// A line drawn back to its start.
    public var isLoop: Bool {
        guard kind == .line, let points, points.count > 3, let first = points.first, let last = points.last
        else { return false }
        return abs(first.x - last.x) < 8 && abs(first.y - last.y) < 8
    }

    /// With a fill, a loop is an area of any shape.
    public var isFilledLoop: Bool { style.fill != nil && isLoop }

    /// An outline may only be left out where a fill still shows.
    public mutating func staySeen() {
        let hasArea = kind.isShape && kind != .frame || isLoop
        if !style.hasStroke, !hasArea || style.fill == nil { style.stroke = "ink" }
    }
}
