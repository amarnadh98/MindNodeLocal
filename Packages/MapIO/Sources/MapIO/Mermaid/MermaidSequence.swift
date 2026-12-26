import Foundation
import MapCore

/// A parsed `sequenceDiagram`: who takes part, and what passes between
/// them from top to bottom.
struct MermaidSequence {
    private enum Step {
        case message(from: String, to: String, text: String, isDashed: Bool, head: DrawStyle.Head)
        case note(over: [String], side: String, text: String)
        case open(title: String)
        case part(title: String)
        case close
    }

    private var people: [(id: String, name: String, isActor: Bool)] = []
    private var steps: [Step] = []

    init(_ lines: [String]) {
        for line in lines { read(line) }
    }

    private mutating func join(_ id: String, name: String? = nil, isActor: Bool = false) {
        if let known = people.firstIndex(where: { $0.id == id }) {
            if let name { people[known].name = name }
        } else {
            people.append((id, name ?? id, isActor))
        }
    }

    private static let blocks: Set<String> = ["alt", "opt", "loop", "par", "critical", "break", "rect", "box"]

    private mutating func read(_ line: String) {
        let word = String(line.prefix { !$0.isWhitespace })
        let rest = line.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
        switch word {
        case "participant", "actor":
            let parts = rest.components(separatedBy: " as ")
            join(
                parts[0].trimmingCharacters(in: .whitespaces),
                name: parts.count > 1 ? MermaidIO.words(parts[1...].joined(separator: " as ")) : nil,
                isActor: word == "actor")
        case "Note", "note":
            guard let colon = rest.firstIndex(of: ":") else { return }
            let place = rest[..<colon]
            let text = MermaidIO.words(String(rest[rest.index(after: colon)...]))
            for side in ["over", "left of", "right of"] where place.lowercased().hasPrefix(side) {
                let ids = place.dropFirst(side.count).split(separator: ",").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                for id in ids { join(id) }
                steps.append(.note(over: ids, side: side, text: text))
            }
        case "end": steps.append(.close)
        case "else", "and", "option": steps.append(.part(title: MermaidIO.words(rest)))
        case _ where Self.blocks.contains(word):
            let isPlain = word == "rect" || word == "box"
            steps.append(.open(title: isPlain ? "" : MermaidIO.words(word + " " + rest)))
        default: readMessage(line)
        }
    }

    private mutating func readMessage(_ line: String) {
        let pattern = "^(.+?)\\s*(<<-->>|<<->>|-->>|->>|--x|-x|--\\)|-\\)|-->|->)\\s*[+-]?\\s*([^:]+?)\\s*(?::(.*))?$"
        guard let expression = try? NSRegularExpression(pattern: pattern),
            let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
        else { return }
        func group(_ number: Int) -> String {
            Range(match.range(at: number), in: line).map { String(line[$0]) } ?? ""
        }
        let (from, arrow, to) = (group(1), group(2), group(3))
        join(from)
        join(to)
        let head: DrawStyle.Head =
            arrow.hasSuffix("x") ? .bar : arrow.hasSuffix(">>") || arrow.hasSuffix(")") ? .arrow : .none
        steps.append(
            .message(
                from: from, to: to, text: MermaidIO.words(group(4)), isDashed: arrow.contains("--"), head: head))
    }

    func elements() -> [DrawElement]? {
        guard !people.isEmpty, people.count <= 60, steps.count <= 1000 else { return nil }
        let columns = self.columns()
        var body: [DrawElement] = []
        var frames: [DrawElement] = []
        var open: [(title: String, top: Double)] = []
        var level = 110.0
        /// Where notes interrupt the lifelines they lie on.
        var gaps: [(across: ClosedRange<Double>, down: ClosedRange<Double>)] = []
        let edge = (columns.first ?? 0) - margin
        func add(_ element: DrawElement, points: [CGPoint] = []) {
            var element = element
            element.seed = body.count + frames.count + 1
            if !points.isEmpty { element.setPoints(points.map { ModelOffset(x: $0.x, y: $0.y) }) }
            body.append(element)
        }
        func close() {
            guard let block = open.popLast(), !block.title.isEmpty else { return }
            let inset = Double(open.count) * 14
            let (left, right) = (edge + inset, (columns.last ?? 0) + 86 - inset)
            var frame = DrawElement(
                id: "block-\(frames.count)", kind: .frame, x: left, y: block.top, width: right - left,
                height: level - block.top + 6, text: block.title,
                style: DrawStyle(stroke: "gray", dash: .dashed, sloppiness: .clean, fontSize: 16, align: .left))
            frame.seed = 700 + frames.count
            frames.append(frame)
            level += 20
        }
        for (number, step) in steps.enumerated() {
            switch step {
            case .message(let from, let to, let text, let isDashed, let head):
                guard let start = column(of: from, in: columns), let end = column(of: to, in: columns) else { continue }
                level += 34 + MermaidIO.size(MermaidIO.wrapped(text, at: 30)).height * 0.8
                var style = DrawStyle(dash: isDashed ? .dashed : .solid, fontSize: 16, endHead: head)
                if start == end {
                    style.route = .curved
                    add(
                        DrawElement(id: "message-\(number)", kind: .arrow, style: style),
                        points: [(0, 0), (52, 4), (52, 30), (0, 34)].map { CGPoint(x: start + $0.0, y: level + $0.1) })
                    words(text, "words-\(number)", left: start + 62, middle: level + 17, add)
                    level += 34
                } else {
                    add(
                        DrawElement(id: "message-\(number)", kind: .arrow, style: style),
                        points: [CGPoint(x: start, y: level), CGPoint(x: end, y: level)])
                    let size = MermaidIO.size(MermaidIO.wrapped(text, at: 30))
                    words(
                        text, "words-\(number)", left: (start + end) / 2 - size.width * 0.4,
                        middle: level - 8 - size.height * 0.4, add)
                }
            case .note(let ids, let side, let text):
                let spots = ids.compactMap { column(of: $0, in: columns) }
                guard let low = spots.min(), let high = spots.max() else { continue }
                let wrapped = MermaidIO.wrapped(text)
                let size = MermaidIO.size(wrapped)
                let width = max(size.width * 0.8 + 32, 90, side == "over" ? high - low + 60 : 0)
                let left =
                    side == "over" ? (low + high) / 2 - width / 2 : side == "left of" ? low - width - 14 : high + 14
                level += 26
                add(
                    DrawElement(
                        id: "note-\(number)", kind: .note, x: left, y: level, width: width,
                        height: size.height * 0.8 + 26, text: wrapped, style: DrawStyle(fill: "yellow", fontSize: 16)))
                gaps.append((left...(left + width), level...(level + size.height * 0.8 + 26)))
                level += size.height * 0.8 + 26
            case .open(let title):
                level += 24
                open.append((title, level))
                if !title.isEmpty { level += 26 }
            case .part(let title):
                level += 26
                let inset = Double(max(open.count - 1, 0)) * 14
                add(
                    DrawElement(
                        id: "divider-\(number)", kind: .line,
                        style: DrawStyle(
                            stroke: "gray", strokeWidth: 1.25, dash: .dashed, sloppiness: .clean, endHead: .none)),
                    points: [
                        CGPoint(x: edge + inset, y: level - 6),
                        CGPoint(x: (columns.last ?? 0) + 86 - inset, y: level - 6),
                    ])
                words(
                    title.isEmpty ? "else" : title, "part-\(number)",
                    left: edge + 14 + Double(max(open.count - 1, 0)) * 14,
                    middle: level + 10, add)
                level += 18
            case .close:
                level += 18
                close()
            }
        }
        while !open.isEmpty { close() }
        return frames + lifelines(columns, down: level + 50, gaps: gaps) + body
    }

    private func words(
        _ text: String, _ id: String, left: Double, middle: Double, _ add: (DrawElement, [CGPoint]) -> Void
    ) {
        guard !text.isEmpty else { return }
        let wrapped = MermaidIO.wrapped(text, at: 30)
        let size = MermaidIO.size(wrapped)
        add(
            DrawElement(
                id: id, kind: .text, x: left, y: middle - size.height * 0.4, width: size.width * 0.8,
                height: size.height * 0.8, text: wrapped, style: DrawStyle(fontSize: 16)), [])
    }

    private func column(of id: String, in columns: [Double]) -> Double? {
        people.firstIndex { $0.id == id }.map { columns[$0] }
    }

    /// Room left of the first lifeline, so a block's title stays clear of it.
    private var margin: Double {
        var widest = 0.0
        for step in steps {
            switch step {
            case .open(let title), .part(let title): widest = max(widest, MermaidIO.size(title).width * 0.8)
            default: break
            }
        }
        return max(86, widest + 50)
    }

    private func boxWidth(_ name: String) -> Double { max(MermaidIO.size(MermaidIO.wrapped(name)).width + 36, 110) }

    /// Far enough apart for the names and for the words between neighbours.
    private func columns() -> [Double] {
        var columns = [0.0]
        for index in people.indices.dropFirst() {
            var room = (boxWidth(people[index - 1].name) + boxWidth(people[index].name)) / 2 + 44
            for case .message(let from, let to, let text, _, _) in steps {
                let width = MermaidIO.size(MermaidIO.wrapped(text, at: 30)).width * 0.8
                let pair = [from, to].compactMap { id in people.firstIndex { $0.id == id } }.sorted()
                if pair == [index - 1, index] { room = max(room, width + 50) }
                if pair == [index - 1, index - 1] { room = max(room, width + 90) }
            }
            columns.append(columns[index - 1] + room)
        }
        return columns
    }

    private func lifelines(
        _ columns: [Double], down: Double, gaps: [(across: ClosedRange<Double>, down: ClosedRange<Double>)]
    ) -> [DrawElement] {
        zip(people, columns).enumerated().flatMap { index, entry -> [DrawElement] in
            let (person, middle) = entry
            let name = MermaidIO.wrapped(person.name)
            let width = person.isActor ? 70 : boxWidth(person.name)
            var pieces: [(Double, Double)] = []
            var top = 86.0
            for gap in gaps where gap.across.contains(middle) {
                pieces.append((top, gap.down.lowerBound))
                top = gap.down.upperBound
            }
            pieces.append((top, down))
            let lines = pieces.enumerated().map { number, piece in
                var line = DrawElement(
                    id: "life-\(index)-\(number)", kind: .line,
                    style: DrawStyle(
                        stroke: "gray", strokeWidth: 1.25, dash: .dashed, sloppiness: .clean, endHead: .none),
                    seed: 300 + index)
                line.setPoints([ModelOffset(x: middle, y: piece.0), ModelOffset(x: middle, y: piece.1)])
                return line
            }
            return lines + [
                DrawElement(
                    id: "person-\(index)", kind: person.isActor ? .person : .rectangle, x: middle - width / 2, y: 0,
                    width: width, height: 80, text: name,
                    style: DrawStyle(fill: person.isActor ? nil : "blue", rounded: true), seed: 400 + index)
            ]
        }
    }
}
