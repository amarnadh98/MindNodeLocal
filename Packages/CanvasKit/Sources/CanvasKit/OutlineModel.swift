import Foundation
import MapCore

/// One displayed outline row: the node id plus its nesting level
/// (0 = root section header). Pure data — the outline view, the tests
/// and any future projection all agree on this value.
public struct OutlineRow: Equatable, Sendable {
    public let id: String
    public let depth: Int

    public init(id: String, depth: Int) {
        self.id = id
        self.depth = depth
    }
}

/// The outline's display options (F-OUT-5): inline note previews,
/// image thumbnails, tag pills and the open-tasks-only filter. Pure
/// data; the host persists them in UserDefaults and rebuilds the row
/// projection when they change.
public struct OutlineOptions: Equatable, Sendable, Hashable {
    /// Show the first ~2 lines of a note under the title.
    public var showsNotes: Bool
    /// Show an image thumbnail on the row.
    public var showsImages: Bool
    /// Show the node's tag pills.
    public var showsTags: Bool
    /// Restrict the outline to open tasks and their ancestors.
    public var showsOpenTasksOnly: Bool

    public init(
        showsNotes: Bool = false,
        showsImages: Bool = true,
        showsTags: Bool = true,
        showsOpenTasksOnly: Bool = false
    ) {
        self.showsNotes = showsNotes
        self.showsImages = showsImages
        self.showsTags = showsTags
        self.showsOpenTasksOnly = showsOpenTasksOnly
    }

    public static let `default` = OutlineOptions()
}

/// Pure, headless model → outline projection (F-OUT, SPEC §5.9): the
/// row order, the displayed children of every item, and the row list a
/// fresh rebuild must produce. The `NSOutlineView` datasource calls
/// these; the randomized consistency test re-derives them through an
/// independent walk and demands agreement after every store change.
///
/// No AppKit, no state: everything is a function of the model (plus a
/// side resolver the host supplies from the live scene, see
/// `displayedChildren`). Folding is NOT separate state — disclosure
/// mirrors `node.folded` (one source of truth, F-LAY-14): a folded
/// node's children simply never enter the projection.
public enum OutlineModel {
    /// The rows a fresh outline displays for `model`: roots in creation
    /// order, then a depth-first walk where a node's children appear
    /// iff it is not folded. `options` applies F-OUT-5's open-tasks
    /// filter — a row whose subtree holds no open task is absent.
    public static func rows(
        in model: MapModel, options: OutlineOptions = .default,
        sideOf: (String) -> SidePin?
    ) -> [OutlineRow] {
        let scope = options.showsOpenTasksOnly ? openTaskScope(in: model) : nil
        return rows(in: model, scope: scope, sideOf: sideOf)
    }

    /// The projection restricted to a precomputed `scope` (nil = no
    /// filter) — the host's fast path when it already walked the model.
    public static func rows(
        in model: MapModel, scope: Set<String>?, sideOf: (String) -> SidePin?
    ) -> [OutlineRow] {
        var result: [OutlineRow] = []

        func walk(_ id: String, depth: Int) {
            result.append(OutlineRow(id: id, depth: depth))
            guard let node = model.nodes[id], !node.folded else { return }
            for child in displayedChildren(of: id, in: model, scope: scope, sideOf: sideOf) {
                walk(child, depth: depth + 1)
            }
        }

        for root in model.roots where scope?.contains(root) ?? true {
            walk(root, depth: 0)
        }
        return result
    }

    /// The children of `parent` (nil = the root list) as the outline
    /// displays them.
    ///
    /// **Clockwise rule (first level only).** On a balanced mind map
    /// the root's children fan out on both sides. Reading them
    /// "clockwise" — the eye's path around the root, starting at
    /// 12 o'clock — means: the **right side top→bottom** (1 → 3 → 5
    /// o'clock), then the **left side bottom→top** (7 → 9 → 11
    /// o'clock). That reading order keeps the outline contiguous with
    /// the map: the last right-side child is followed by the left-side
    /// child that visually sits right under it, and the walk ends at
    /// the left side's topmost child, next to the first right one.
    ///
    /// When all children sit on one side (a one-sided map, an org
    /// chart, or a balanced map that partitioned every child onto one
    /// side) there is nothing to reorder: the visual order IS the model
    /// order, top→bottom, on either side. Deeper levels are never
    /// permuted — a subtree renders its children in model order.
    public static func displayedChildren(
        of parent: String?, in model: MapModel, options: OutlineOptions = .default,
        sideOf: (String) -> SidePin?
    ) -> [String] {
        let scope = options.showsOpenTasksOnly ? openTaskScope(in: model) : nil
        return displayedChildren(of: parent, in: model, scope: scope, sideOf: sideOf)
    }

    /// The children of `parent` restricted to `scope` (nil = no filter)
    /// — the datasource's fast path, where the host computes the scope
    /// once per reload instead of once per item.
    public static func displayedChildren(
        of parent: String?, in model: MapModel, scope: Set<String>?,
        sideOf: (String) -> SidePin?
    ) -> [String] {
        guard let parent else {
            guard let scope else { return model.roots }
            return model.roots.filter { scope.contains($0) }
        }
        let children = model.nodes[parent]?.children ?? []
        let visible = scope.map { allowed in children.filter { allowed.contains($0) } } ?? children
        // Only a root's children (first level) can straddle both sides.
        guard model.nodes[parent]?.parent == nil else { return visible }
        let right = visible.filter { sideOf($0) != .left }
        guard !right.isEmpty, right.count != visible.count else { return visible }
        let left = visible.filter { sideOf($0) == .left }
        return right + left.reversed()
    }

    /// The ids F-OUT-5's "Open tasks only" filter keeps: every open
    /// task (a task node that is not done) plus all of its ancestors.
    /// One iterative post-order pass, so a 5k-node map stays cheap and
    /// the walk is cycle-safe on a malformed model.
    public static func openTaskScope(in model: MapModel) -> Set<String> {
        var state: [String: UInt8] = [:]
        var keep: [String: Bool] = [:]
        var stack: [(id: String, expanded: Bool)] = []
        for root in model.roots.reversed() {
            stack.append((root, false))
        }
        while let frame = stack.popLast() {
            guard let node = model.nodes[frame.id] else { continue }
            if frame.expanded {
                state[frame.id] = 2
                var value = node.task.map { !$0.done } ?? false
                if !value {
                    value = node.children.contains { keep[$0] == true }
                }
                keep[frame.id] = value
                continue
            }
            // 1 = on the stack (a cycle), 2 = done.
            guard state[frame.id] == nil else { continue }
            state[frame.id] = 1
            stack.append((frame.id, true))
            for child in node.children.reversed() {
                stack.append((child, false))
            }
        }
        return Set(keep.compactMap { $0.value ? $0.key : nil })
    }

    /// The row F-OUT-6's type-select jumps to: the first row after
    /// `currentID` (wrapping) whose title starts with `prefix`, case-
    /// and diacritic-insensitively. Nil when nothing matches.
    public static func typeSelectTarget(
        prefix: String, from currentID: String?, in rows: [OutlineRow],
        title: (String) -> String
    ) -> String? {
        let query = normalized(prefix)
        guard !query.isEmpty, !rows.isEmpty else { return nil }
        let start: Int
        if let currentID, let index = rows.firstIndex(where: { $0.id == currentID }) {
            start = (index + 1) % rows.count
        } else {
            start = 0
        }
        for offset in 0..<rows.count {
            let row = rows[(start + offset) % rows.count]
            if normalized(title(row.id)).hasPrefix(query) {
                return row.id
            }
        }
        return nil
    }

    private static func normalized(_ text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: .current)
    }

    /// The row displayed directly above `id` (nil when `id` is the very
    /// first row). Pure walk of `rows(in:)`.
    public static func previousRow(
        before id: String, in model: MapModel, sideOf: (String) -> SidePin?
    ) -> OutlineRow? {
        let all = rows(in: model, sideOf: sideOf)
        guard let index = all.firstIndex(where: { $0.id == id }), index > 0 else { return nil }
        return all[index - 1]
    }

    /// The previous sibling of `id` **in displayed order** (nil when the
    /// row is the first of its group). On the left side of a balanced
    /// root this differs from the model's previous child — the outline
    /// user's "up" is the displayed one.
    public static func previousDisplayedSibling(
        of id: String, in model: MapModel, sideOf: (String) -> SidePin?
    ) -> String? {
        let parent = model.nodes[id]?.parent
        let siblings = displayedChildren(of: parent, in: model, sideOf: sideOf)
        guard let slot = siblings.firstIndex(of: id), slot > 0 else { return nil }
        return siblings[slot - 1]
    }

    /// The next/previous displayed row (F-OUT-3 arrow navigation),
    /// bounded by the row list.
    public static func adjacentRow(
        to id: String, downward: Bool, in model: MapModel, sideOf: (String) -> SidePin?
    ) -> String? {
        let all = rows(in: model, sideOf: sideOf)
        guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
        let target = downward ? index + 1 : index - 1
        guard all.indices.contains(target) else { return nil }
        return all[target].id
    }

    /// The model-side resolver when no scene exists: a pinned
    /// `node.side` wins, free children default to the right side. The
    /// host replaces this with scene-derived sides (`CanvasScene`
    /// branches) so the outline follows what the map actually shows.
    public static func modelSides(in model: MapModel) -> (String) -> SidePin? {
        { id in model.nodes[id]?.side ?? SidePin.right }
    }

    /// Every strict descendant of `ids`, breadth-safe. Cycle-guarded
    /// (the validator rejects cycles; this is defensive only).
    public static func descendantIDs(of ids: [String], in model: MapModel) -> Set<String> {
        var result: Set<String> = []
        var stack = ids
        var visited: Set<String> = []
        while let current = stack.popLast() {
            guard visited.insert(current).inserted else { continue }
            for child in model.nodes[current]?.children ?? [] {
                result.insert(child)
                stack.append(child)
            }
        }
        return result
    }
}
