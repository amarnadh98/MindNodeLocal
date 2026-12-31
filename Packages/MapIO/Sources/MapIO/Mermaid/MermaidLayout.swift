import Foundation
import MapCore

/// Places a flowchart in layers along its direction: a node comes after
/// everything that leads to it. Each subgraph has a lane of its own across
/// the layers, so its frame never holds a stranger, and a link that skips
/// layers bends around what lies between.
struct MermaidLayout {
    private struct Spot {
        /// Nil for a bend in a long link.
        var node: String?
        var group: Int?
        var rank = 0
        /// Extent across the layers and along them.
        var breadth = 24.0
        var depth = 0.0
        var middle = 0.0
        var neighbours: [Int] = []
    }

    private let flow: MermaidFlow
    private var spots: [Spot] = []
    private var index: [String: Int] = [:]
    /// Where links out of a subgraph start.
    private var exits: [String: Int] = [:]
    /// The spots of each layer, in order.
    private var layers: [[Int]] = []
    /// The bends of each link, from its start to its end.
    private var bends: [[Int]] = []
    private var lanes: [Int: (from: Double, to: Double)] = [:]
    private var starts: [Double] = []

    private static let gap = 44.0
    private static let pad = 28.0
    private static let title = 34.0

    init(_ flow: MermaidFlow) {
        self.flow = flow
        makeSpots()
        rank()
        bendLongLinks()
        sortLayers()
        placeAcross()
        placeAlong()
    }

    // MARK: layers

    private mutating func makeSpots() {
        for id in flow.order {
            guard let node = flow.nodes[id] else { continue }
            let size = Self.size(of: node)
            index[id] = spots.count
            spots.append(
                Spot(
                    node: id, group: node.group,
                    breadth: flow.direction.isHorizontal ? size.height : size.width,
                    depth: flow.direction.isHorizontal ? size.width : size.height))
        }
        // A link to a subgraph leads to its first node, one from it leaves
        // after its last.
        for (number, group) in flow.groups.enumerated() where index[group.id] == nil {
            let inside = spots.indices.filter { chain(spots[$0].group).contains(number) }
            let ids = Set(inside.compactMap { spots[$0].node })
            let own = flow.links.filter { ids.contains($0.from) && ids.contains($0.to) }
            let (led, leading) = (Set(own.map(\.to)), Set(own.map(\.from)))
            index[group.id] = inside.first { !led.contains(spots[$0].node ?? "") } ?? inside.first
            exits[group.id] = inside.last { !leading.contains(spots[$0].node ?? "") } ?? inside.last
        }
        makeRoomForLabels()
    }

    /// The labels of links that meet at one node sit halfway to it, so half
    /// as far apart as the nodes at their other ends.
    private mutating func makeRoomForLabels() {
        var met: [Int: [(other: Int, label: Double)]] = [:]
        for link in flow.links {
            guard let text = link.text, let (from, to) = ends(link) else { continue }
            let words = MermaidIO.size(MermaidIO.wrapped(text))
            let label = (flow.direction.isHorizontal ? words.height : words.width) * 0.8
            met[from, default: []].append((to, label))
            met[to, default: []].append((from, label))
        }
        for links in met.values where links.count > 1 {
            for link in links { spots[link.other].breadth = max(spots[link.other].breadth, link.label * 2) }
        }
    }

    private static func size(of node: MermaidFlow.Node) -> CGSize {
        if node.isRecord {
            let words = MermaidIO.size(node.text)
            return CGSize(width: max(words.width * 0.8 + 32, 120), height: words.height * 0.8 + 28)
        }
        let words = MermaidIO.size(MermaidIO.wrapped(node.text))
        let box = CGSize(width: max(words.width + 44, 110), height: max(words.height + 34, 64))
        return switch node.kind {
        case .diamond: CGSize(width: box.width * 1.5, height: box.height * 1.6)
        case .ellipse: CGSize(width: box.width * 1.15, height: max(box.height * 1.2, 80))
        case .cylinder, .document, .cloud: CGSize(width: box.width, height: box.height + 22)
        case .hexagon, .parallelogram, .queue: CGSize(width: box.width + 40, height: box.height)
        default: box
        }
    }

    /// The groups around something, innermost first.
    private func chain(_ group: Int?) -> [Int] {
        var result: [Int] = []
        var next = group
        while let current = next {
            result.append(current)
            next = flow.groups[current].parent
        }
        return result
    }

    private func ends(_ link: MermaidFlow.Link) -> (Int, Int)? {
        guard let from = exits[link.from] ?? index[link.from], let to = index[link.to], from != to else { return nil }
        return (from, to)
    }

    /// Longest path from the sources; a link that closes a circle counts
    /// the other way round.
    private mutating func rank() {
        var next = [[Int]](repeating: [], count: spots.count)
        for case (let from, let to)? in flow.links.map(ends) { next[from].append(to) }
        var state = [Int](repeating: 0, count: spots.count)
        var forward = [[Int]](repeating: [], count: spots.count)
        var sorted: [Int] = []
        for root in spots.indices where state[root] == 0 {
            // Depth first without recursion: a chain can be long.
            var stack = [(spot: root, child: 0)]
            state[root] = 1
            while let (spot, child) = stack.last {
                guard child < next[spot].count else {
                    state[spot] = 2
                    sorted.append(spot)
                    stack.removeLast()
                    continue
                }
                stack[stack.count - 1].child += 1
                let target = next[spot][child]
                if state[target] == 1 {
                    forward[target].append(spot)
                } else {
                    forward[spot].append(target)
                    if state[target] == 0 {
                        state[target] = 1
                        stack.append((target, 0))
                    }
                }
            }
        }
        for spot in sorted.reversed() {
            for target in forward[spot] { spots[target].rank = max(spots[target].rank, spots[spot].rank + 1) }
        }
        // A source stands right before what it leads to, not at the far edge.
        for spot in sorted where !forward[spot].isEmpty && !forward.contains(where: { $0.contains(spot) }) {
            spots[spot].rank = (forward[spot].map { spots[$0].rank }.min() ?? 1) - 1
        }
    }

    private mutating func bendLongLinks() {
        for link in flow.links {
            var passed: [Int] = []
            if let (from, to) = ends(link) {
                let isForward = spots[from].rank <= spots[to].rank
                let (low, high) = isForward ? (from, to) : (to, from)
                let common = chain(spots[low].group).first { chain(spots[high].group).contains($0) }
                var last = low
                for rank in (spots[low].rank + 1)..<max(spots[high].rank, spots[low].rank + 1) {
                    spots.append(Spot(node: nil, group: common, rank: rank))
                    passed.append(spots.count - 1)
                    join(last, spots.count - 1)
                    last = spots.count - 1
                }
                join(last, high)
                if !isForward { passed.reverse() }
            }
            bends.append(passed)
        }
    }

    private mutating func join(_ one: Int, _ other: Int) {
        spots[one].neighbours.append(other)
        spots[other].neighbours.append(one)
    }

    /// Fewer crossings: each spot moves toward the middle of its neighbours
    /// in the layer before, then in the layer after.
    private mutating func sortLayers() {
        let count = (spots.map(\.rank).max() ?? 0) + 1
        layers = (0..<count).map { rank in spots.indices.filter { spots[$0].rank == rank } }
        var place = [Double](repeating: 0, count: spots.count)
        func number() -> [Double] {
            var result = place
            for layer in layers {
                for (position, spot) in layer.enumerated() {
                    result[spot] = (Double(position) + 0.5) / Double(layer.count)
                }
            }
            return result
        }
        place = number()
        for sweep in 0..<8 {
            let isDown = sweep.isMultiple(of: 2)
            for rank in isDown ? Array(layers.indices) : layers.indices.reversed() {
                func pull(_ spot: Int) -> Double {
                    let near = spots[spot].neighbours.filter { spots[$0].rank == rank + (isDown ? -1 : 1) }
                    guard !near.isEmpty else { return place[spot] }
                    return near.map { place[$0] }.reduce(0, +) / Double(near.count)
                }
                let pulls = Dictionary(uniqueKeysWithValues: layers[rank].map { ($0, pull($0)) })
                layers[rank] = layers[rank].enumerated().sorted {
                    let (one, other) = (pulls[$0.element] ?? 0, pulls[$1.element] ?? 0)
                    return one == other ? $0.offset < $1.offset : one < other
                }.map(\.element)
                place = number()
            }
        }
    }

    // MARK: across

    private func members(of group: Int?) -> [Int] {
        spots.indices.filter { group == nil || chain(spots[$0].group).contains(group ?? -1) }
    }

    private func breadth(of row: [Int]) -> Double {
        row.map { spots[$0].breadth }.reduce(0, +) + Self.gap * Double(max(row.count - 1, 0))
    }

    /// Gives `group` its room from `start` on and returns where it ends.
    /// Its own nodes get a lane beside its subgroups — or the whole breadth
    /// in layers where there is no subgroup to keep clear of.
    private mutating func placeLane(of group: Int?, from start: Double) -> Double {
        let subgroups = flow.groups.indices.filter { flow.groups[$0].parent == group && !members(of: $0).isEmpty }
        let taken = Set(
            subgroups.flatMap { subgroup -> [Int] in
                let ranks = members(of: subgroup).map { spots[$0].rank }
                return Array((ranks.min() ?? 0)...(ranks.max() ?? 0))
            })
        let rows = layers.map { $0.filter { spots[$0].group == group } }
        var end = start
        for (rank, row) in rows.enumerated() where taken.contains(rank) && !row.isEmpty {
            end = max(end, start + breadth(of: row))
        }
        let lane = (start, end)
        if end > start, !subgroups.isEmpty { end += Self.gap }
        // Subgroups lie in the order their nodes were sorted into.
        let positions = Dictionary(
            uniqueKeysWithValues: subgroups.map { subgroup in
                let inside = Set(members(of: subgroup))
                let spread = layers.flatMap { layer in
                    layer.enumerated().filter { inside.contains($0.element) }
                        .map { Double($0.offset) / Double(layer.count) }
                }
                return (subgroup, spread.reduce(0, +) / Double(max(spread.count, 1)))
            })
        for subgroup in subgroups.sorted(by: { (positions[$0] ?? 0, $0) < (positions[$1] ?? 0, $1) }) {
            let inner = placeLane(of: subgroup, from: end + Self.pad)
            lanes[subgroup] = (end, inner + Self.pad)
            end = inner + Self.pad + Self.gap
        }
        if !subgroups.isEmpty { end -= Self.gap }
        for (rank, row) in rows.enumerated() where !taken.contains(rank) {
            end = max(end, start + breadth(of: row))
        }
        for (rank, row) in rows.enumerated() where !row.isEmpty {
            settle(row, within: taken.contains(rank) ? lane : (start, end), wish: nil)
        }
        rooms[group ?? -1] = (lane, (start, end), taken)
        return end
    }

    private var rooms: [Int: (lane: (Double, Double), whole: (Double, Double), taken: Set<Int>)] = [:]

    private mutating func placeAcross() {
        _ = placeLane(of: nil, from: 0)
        // Straighten: every row drifts toward its neighbours, inside its room.
        for sweep in 0..<12 {
            for rank in sweep.isMultiple(of: 2) ? Array(layers.indices) : layers.indices.reversed() {
                let rows = Dictionary(grouping: layers[rank]) { spots[$0].group ?? -1 }
                for (group, row) in rows {
                    guard let room = rooms[group] else { continue }
                    settle(row, within: room.taken.contains(rank) ? room.lane : room.whole) { spot, spots in
                        let near = spots[spot].neighbours.map { spots[$0].middle }
                        return near.isEmpty ? spots[spot].middle : near.reduce(0, +) / Double(near.count)
                    }
                }
            }
        }
    }

    /// Puts a row where it wishes to be without overlaps, inside `room`.
    private mutating func settle(
        _ row: [Int], within room: (Double, Double), wish: ((Int, [Spot]) -> Double)?
    ) {
        guard let wish else {
            var edge = (room.0 + room.1 - breadth(of: row)) / 2
            for spot in row {
                spots[spot].middle = edge + spots[spot].breadth / 2
                edge += spots[spot].breadth + Self.gap
            }
            return
        }
        let wishes = row.map { wish($0, spots) }
        var edges: [Double] = []
        for (position, spot) in row.enumerated() {
            let free = edges.last.map { $0 + spots[row[position - 1]].breadth + Self.gap } ?? -.infinity
            edges.append(max(wishes[position] - spots[spot].breadth / 2, free))
        }
        // Pushing went one way only: give half of it back, on average.
        let drift =
            zip(row, edges).enumerated().map { $1.1 + spots[$1.0].breadth / 2 - wishes[$0] }.reduce(0, +)
            / Double(max(row.count, 1))
        edges = edges.map { $0 - drift }
        var limit = room.1
        for position in row.indices.reversed() {
            edges[position] = min(edges[position], limit - spots[row[position]].breadth)
            limit = edges[position] - Self.gap
        }
        limit = room.0
        for position in row.indices {
            edges[position] = max(edges[position], limit)
            limit = edges[position] + spots[row[position]].breadth + Self.gap
            spots[row[position]].middle = edges[position] + spots[row[position]].breadth / 2
        }
    }

    // MARK: along

    private mutating func placeAlong() {
        var room = [Double](repeating: 84, count: layers.count)
        for link in flow.links {
            guard let text = link.text, let (from, to) = ends(link) else { continue }
            let words = MermaidIO.size(MermaidIO.wrapped(text))
            // A frame begins well before its first node.
            let frames = [link.from, link.to].filter { flow.nodes[$0] == nil }.count
            let need =
                (flow.direction.isHorizontal ? words.width : words.height) + 64
                + Double(frames) * (Self.pad + Self.title)
            for rank in min(spots[from].rank, spots[to].rank)..<max(spots[from].rank, spots[to].rank) {
                room[rank] = max(room[rank], need)
            }
        }
        if !flow.groups.isEmpty { room = room.map { max($0, 130) } }
        var edge = 0.0
        for (rank, layer) in layers.enumerated() {
            starts.append(edge)
            edge += (layer.map { spots[$0].depth }.max() ?? 0) + room[rank]
        }
    }

    private func depth(of rank: Int) -> Double { layers[rank].map { spots[$0].depth }.max() ?? 0 }

    /// From across and along to the page.
    private func point(across: Double, along: Double) -> CGPoint {
        let along = flow.direction.isReversed ? -along : along
        return flow.direction.isHorizontal ? CGPoint(x: along, y: across) : CGPoint(x: across, y: along)
    }

    private func middle(of spot: Int) -> CGPoint {
        let rank = spots[spot].rank
        return point(across: spots[spot].middle, along: starts[rank] + depth(of: rank) / 2)
    }
}

// MARK: elements

extension MermaidLayout {
    private static let fills: [DrawElement.Kind: String] = [
        .cylinder: "purple", .diamond: "yellow", .hexagon: "orange", .ellipse: "green", .queue: "teal",
        .document: "gray", .cloud: "teal", .parallelogram: "orange",
    ]

    func elements() -> [DrawElement] {
        frames() + boxes() + arrows()
    }

    private func boxes() -> [DrawElement] {
        spots.indices.compactMap { spot in
            guard let id = spots[spot].node, let node = flow.nodes[id] else { return nil }
            let (size, middle) = (Self.size(of: node), middle(of: spot))
            var style = DrawStyle(fill: Self.fills[node.kind] ?? "blue", rounded: node.rounded)
            if node.isRecord {
                // Many short lines need a calm background.
                style.fillStyle = .solid
                style.fontSize = 16
                if node.text.contains("\n") { style.align = .left }
            }
            return DrawElement(
                id: "node-" + id, kind: node.kind, x: middle.x - size.width / 2, y: middle.y - size.height / 2,
                width: size.width, height: size.height, text: node.isRecord ? node.text : MermaidIO.wrapped(node.text),
                style: style, seed: spot + 1)
        }
    }

    private func frames() -> [DrawElement] {
        flow.groups.indices.compactMap { number in
            guard let lane = lanes[number] else { return nil }
            let inside = members(of: number)
            let ranks = inside.map { spots[$0].rank }
            guard let low = ranks.min(), let high = ranks.max() else { return nil }
            // Frames inside frames each need their own margin.
            let nested =
                flow.groups.indices.filter { $0 != number && chain($0).contains(number) }
                .map { Double(chain($0).count - chain(number).count) }.max() ?? 0
            let pad = Self.pad * (1 + nested * 0.7)
            let one = point(across: lane.from, along: starts[low] - pad)
            let other = point(across: lane.to, along: starts[high] + depth(of: high) + pad)
            var box = CGRect(
                x: min(one.x, other.x), y: min(one.y, other.y), width: abs(one.x - other.x),
                height: abs(one.y - other.y))
            let title = flow.groups[number].title
            box.origin.y -= Self.title
            box.size.height += Self.title
            box.size.width = max(box.width, MermaidIO.size(title).width + 30)
            var style = DrawStyle(dash: .dashed, sloppiness: .clean, align: .left)
            style.fill = nil
            return DrawElement(
                id: "group-\(number)", kind: .frame, x: box.minX, y: box.minY, width: box.width, height: box.height,
                text: title, style: style, seed: 500 + number)
        }
    }

    private func arrows() -> [DrawElement] {
        var seen: [Set<Int>: Int] = [:]
        return flow.links.enumerated().compactMap { number, link in
            guard let (from, to) = ends(link), !link.isHidden else { return nil }
            var points = [middle(of: from)] + bends[number].map(middle(of:)) + [middle(of: to)]
            // A second link between the same two swings out to the side.
            let twins = seen[[from, to], default: 0]
            seen[[from, to]] = twins + 1
            if twins > 0, points.count == 2 {
                let out = 46.0 * Double((twins + 1) / 2) * (twins.isMultiple(of: 2) ? -1 : 1)
                let half = CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
                points.insert(
                    flow.direction.isHorizontal
                        ? CGPoint(x: half.x, y: half.y + out) : CGPoint(x: half.x + out, y: half.y), at: 1)
            }
            var element = DrawElement(
                id: "link-\(number)", kind: .arrow, text: link.text.map { MermaidIO.wrapped($0) },
                style: DrawStyle(
                    strokeWidth: link.width, dash: link.dash, fontSize: 16, startHead: link.startHead,
                    endHead: link.endHead, route: points.count > 2 ? .curved : .straight),
                seed: 1000 + number, start: DrawBinding(target: target(link.from)),
                end: DrawBinding(target: target(link.to)))
            element.setPoints(points.map { ModelOffset(x: $0.x, y: $0.y) })
            return element
        }
    }

    private func target(_ id: String) -> String {
        if flow.nodes[id] != nil { return "node-" + id }
        return "group-\(flow.groups.firstIndex { $0.id == id } ?? 0)"
    }
}
