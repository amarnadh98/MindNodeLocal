import Foundation
import MapCore

/// A parsed `flowchart`: nodes, links and (nested) subgraphs.
struct MermaidFlow {
    enum Direction: String {
        case down = "TD"
        case top = "TB"
        case up = "BT"
        case right = "LR"
        case left = "RL"
        var isHorizontal: Bool { self == .right || self == .left }
        var isReversed: Bool { self == .up || self == .left }
    }
    struct Node {
        var text: String
        var kind = DrawElement.Kind.rectangle
        var rounded = false
        var group: Int?
        /// A name with a list under it: a table or a class.
        var isRecord = false
    }
    struct Link {
        var from: String
        var to: String
        var text: String?
        var dash = DrawStyle.Dash.solid
        var width = 2.0
        var startHead = DrawStyle.Head.none
        var endHead = DrawStyle.Head.none
        var isHidden = false
    }
    struct Group {
        var id: String
        var title: String
        var parent: Int?
    }

    let direction: Direction
    private(set) var nodes: [String: Node] = [:]
    /// The node ids as they were first named.
    private(set) var order: [String] = []
    private(set) var links: [Link] = []
    private(set) var groups: [Group] = []
    private var open: [Int] = []

    init(direction: Direction, nodes: [String: Node], order: [String], links: [Link], groups: [Group]) {
        (self.direction, self.nodes, self.order) = (direction, nodes, order)
        self.groups = groups
        let ids = Set(nodes.keys).union(groups.map(\.id))
        self.links = links.filter { ids.contains($0.from) && ids.contains($0.to) && $0.from != $0.to }
    }

    init(_ lines: [String], direction: Direction) {
        self.direction = direction
        for line in lines { read(line) }
        // A link may name a subgraph, before or after it is declared.
        let ids = Set(groups.map(\.id))
        order.removeAll { id in
            guard ids.contains(id), nodes[id]?.text == id else { return false }
            nodes[id] = nil
            return true
        }
        links.removeAll { link in
            [link.from, link.to].contains { nodes[$0] == nil && !ids.contains($0) } || link.from == link.to
        }
    }

    private mutating func read(_ line: String) {
        let word = line.prefix { !$0.isWhitespace }
        switch word {
        case "subgraph":
            let rest = line.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
            var (id, title) = (rest, MermaidIO.words(rest))
            if rest.hasSuffix("]"), let bracket = rest.firstIndex(of: "[") {
                id = rest[..<bracket].trimmingCharacters(in: .whitespaces)
                title = MermaidIO.words(String(rest[rest.index(after: bracket)...].dropLast()))
            }
            groups.append(Group(id: id.isEmpty ? title : id, title: title, parent: open.last))
            open.append(groups.count - 1)
        case "end":
            _ = open.popLast()
        case "classDef", "class", "style", "linkStyle", "click", "direction", "accTitle:", "accDescr:":
            break
        default:
            readChain(line)
        }
    }

    /// `A & B --> C -- words --> D`
    private mutating func readChain(_ line: String) {
        var rest = Substring(line)
        guard var from = readNodes(&rest) else { return }
        while let link = Self.readLink(&rest), let next = readNodes(&rest) {
            for start in from {
                for end in next {
                    var copy = link
                    copy.from = start
                    copy.to = end
                    links.append(copy)
                }
            }
            from = next
        }
    }

    private mutating func readNodes(_ rest: inout Substring) -> [String]? {
        var ids: [String] = []
        repeat {
            rest = rest.drop { $0 == "&" || $0.isWhitespace }
            guard let id = readNode(&rest) else { return ids.isEmpty ? nil : ids }
            ids.append(id)
            rest = rest.drop(while: \.isWhitespace)
        } while rest.first == "&"
        return ids
    }

    private struct Bracket {
        var open: String
        var close: [String]
        var kind: DrawElement.Kind
        var rounded: Bool

        init(_ open: String, _ close: [String], _ kind: DrawElement.Kind, _ rounded: Bool) {
            (self.open, self.close) = (open, close)
            (self.kind, self.rounded) = (kind, rounded)
        }
    }

    private static let shapes: [Bracket] = [
        Bracket("(((", [")))"], .ellipse, false), Bracket("((", ["))"], .ellipse, false),
        Bracket("([", ["])"], .rectangle, true),
        Bracket("[[", ["]]"], .rectangle, false), Bracket("[(", [")]"], .cylinder, false),
        Bracket("[/", ["/]", "\\]"], .parallelogram, false), Bracket("[\\", ["\\]", "/]"], .parallelogram, false),
        Bracket("{{", ["}}"], .hexagon, false), Bracket("{", ["}"], .diamond, false),
        Bracket("(", [")"], .rectangle, true),
        Bracket("[", ["]"], .rectangle, false), Bracket(">", ["]"], .rectangle, false),
    ]

    /// The shapes the `@{ shape: … }` form names.
    private static let namedShapes: [String: DrawElement.Kind] = [
        "cyl": .cylinder, "cylinder": .cylinder, "db": .cylinder, "database": .cylinder, "h-cyl": .queue,
        "das": .queue, "circle": .ellipse, "circ": .ellipse, "diam": .diamond, "diamond": .diamond,
        "decision": .diamond, "question": .diamond, "hex": .hexagon, "hexagon": .hexagon, "doc": .document,
        "document": .document, "docs": .document, "cloud": .cloud, "lean-r": .parallelogram,
        "lean-l": .parallelogram, "in-out": .parallelogram, "out-in": .parallelogram,
    ]

    private mutating func readNode(_ rest: inout Substring) -> String? {
        var id = ""
        while let character = rest.first {
            let next = rest.dropFirst().first
            // "a-b" is a name, "a--b" and "a-.-b" are links.
            let isJoint = (character == "-" || character == ".") && next.map { $0.isLetter || $0.isNumber } ?? false
            guard character.isLetter || character.isNumber || character == "_" || isJoint && !id.isEmpty else { break }
            id.append(character)
            rest.removeFirst()
        }
        guard !id.isEmpty else { return nil }
        if nodes[id] == nil {
            nodes[id] = Node(text: id)
            order.append(id)
        }
        if nodes[id]?.group == nil { nodes[id]?.group = open.last }
        if rest.hasPrefix("@{"), let end = rest.firstIndex(of: "}") {
            let body = String(rest[..<end])
            rest = rest[rest.index(after: end)...]
            if let shape = Self.value("shape", in: body) { nodes[id]?.kind = Self.namedShapes[shape] ?? .rectangle }
            if let label = Self.value("label", in: body) { nodes[id]?.text = MermaidIO.words(label) }
        }
        for shape in Self.shapes where rest.hasPrefix(shape.open) {
            var inner = rest.dropFirst(shape.open.count)
            var label = ""
            if inner.first == "\"", let quote = inner.dropFirst().firstIndex(of: "\"") {
                label = String(inner[...quote])
                inner = inner[inner.index(after: quote)...].drop(while: \.isWhitespace)
            }
            guard let close = Self.end(of: shape, in: inner) else { continue }
            label += inner[..<close.lowerBound]
            rest = inner[close.upperBound...]
            let words = MermaidIO.words(label)
            nodes[id]?.text = words.isEmpty ? id : words
            nodes[id]?.kind = shape.kind
            nodes[id]?.rounded = shape.rounded
            break
        }
        if rest.hasPrefix(":::") {
            rest = rest.dropFirst(3).drop { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        }
        return id
    }

    /// Where a label ends. Unquoted labels often hold brackets of their own,
    /// as in `B[f(x)]` or `A[List[int]]`.
    private static func end(of shape: Bracket, in text: Substring) -> Range<Substring.Index>? {
        let found = shape.close.compactMap { text.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
        guard var end = found, let last = shape.close.first?.last else { return found }
        if shape.open.count == 1, let open = shape.open.first, open != ">" {
            var depth = 0
            for index in text.indices {
                if text[index] == open { depth += 1 }
                guard text[index] == last else { continue }
                if depth == 0 { return index..<text.index(after: index) }
                depth -= 1
            }
            return end
        }
        // `((f(x)))`: the label keeps the brackets before the last pair.
        while end.upperBound < text.endIndex, text[end.upperBound] == last {
            end = text.index(after: end.lowerBound)..<text.index(after: end.upperBound)
        }
        return end
    }

    private static func value(_ key: String, in body: String) -> String? {
        guard let found = body.range(of: key + "\\s*:\\s*(\"[^\"]*\"|[^,\\s}]+)", options: .regularExpression)
        else { return nil }
        let value = body[found].drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces)
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }

    /// `-->`, `---|words|`, `-- words -->`, `-. words .->`, `<==>`, `--x` …
    private static func readLink(_ rest: inout Substring) -> Link? {
        rest = rest.drop(while: \.isWhitespace)
        // `e1@-->` names the link itself.
        if let name = rest.range(of: "^[A-Za-z0-9_]+@(?=[-=<xo~])", options: .regularExpression) {
            rest = rest[name.upperBound...]
        }
        let text = String(rest)
        let whole =
            "^([<xo](?=[-=]))?(-{2,}(?=[>xo-])-*|={2,}(?=[>xo=])=*|-\\.+-|~{3,}|-{3,}|={3,})([>xo])?"
        let spoken = "^([<xo](?=[-=]))?(--|==|-\\.)\\s*(.+?)\\s*(-{2,}|={2,}|\\.+-)([>xo])?"
        var link = Link(from: "", to: "")
        let parts: [String?]
        if let match = groups(whole, in: text), let body = match[2], match[3] != nil || body.count > 2 {
            parts = [match[1], body, match[3]]
            rest = rest.dropFirst(match[0]?.count ?? 0)
        } else if let match = groups(spoken, in: text) {
            parts = [match[1], match[2], match[5]]
            link.text = match[3].map(MermaidIO.words)
            rest = rest.dropFirst(match[0]?.count ?? 0)
        } else {
            return nil
        }
        rest = rest.drop(while: \.isWhitespace)
        if rest.first == "|", let end = rest.dropFirst().firstIndex(of: "|") {
            link.text = MermaidIO.words(String(rest[rest.index(after: rest.startIndex)..<end]))
            rest = rest[rest.index(after: end)...]
        }
        if link.text?.isEmpty == true { link.text = nil }
        let body = parts[1] ?? ""
        if body.contains(".") { link.dash = .dashed }
        if body.hasPrefix("=") { link.width = 4 }
        link.isHidden = body.hasPrefix("~")
        link.startHead = head(parts[0])
        link.endHead = head(parts[2])
        return link
    }

    private static func head(_ mark: String?) -> DrawStyle.Head {
        switch mark {
        case ">", "<": .arrow
        case "o": .dot
        case "x": .bar
        default: .none
        }
    }

    private static func groups(_ pattern: String, in text: String) -> [String?]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
            let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }
}
