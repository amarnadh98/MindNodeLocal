import Foundation
import MapCore

/// Reads the diagrams whose boxes list things — `erDiagram`,
/// `classDiagram` — and `stateDiagram`, all placed like a flowchart.
struct MermaidRecords {
    enum Kind { case tables, classes, states }

    private let kind: Kind
    private var direction = MermaidFlow.Direction.down
    private var nodes: [String: MermaidFlow.Node] = [:]
    private var order: [String] = []
    private var links: [MermaidFlow.Link] = []
    private var groups: [MermaidFlow.Group] = []
    private var open: [Int] = []
    /// What a box lists under its name.
    private var members: [String: [String]] = [:]
    /// The box whose `{ … }` is being read.
    private var body: String?
    private var isNote = false

    init(_ lines: [String], kind: Kind) {
        self.kind = kind
        for line in lines { read(line) }
    }

    var flow: MermaidFlow {
        var boxes = nodes
        for (id, list) in members where !list.isEmpty {
            let name = boxes[id]?.text ?? id
            if kind == .states {
                boxes[id]?.text = (name == id ? list : [name] + list).joined(separator: "\n")
            } else {
                let width = ([name] + list).map(\.count).max() ?? 0
                boxes[id]?.text = ([name, String(repeating: "–", count: max(width * 3 / 5, 4))] + list).joined(
                    separator: "\n")
            }
        }
        // A state with states inside is a frame, not a box as well.
        let framed = Set(groups.map(\.id))
        return MermaidFlow(
            direction: direction, nodes: boxes.filter { !framed.contains($0.key) },
            order: order.filter { !framed.contains($0) }, links: links, groups: groups)
    }

    private mutating func read(_ line: String) {
        if isNote {
            isNote = line.lowercased() != "end note"
            return
        }
        if let id = body {
            if line.hasPrefix("}") { body = nil } else { add(line, to: id) }
            return
        }
        if line.hasPrefix("}") {
            _ = open.popLast()
            return
        }
        // `class A { +name }` on one line.
        if let match = Self.match("^([^{]+?)\\s*\\{\\s*(.*?)\\s*\\}$", line), let head = match[1], let inner = match[2]
        {
            read(head + " {")
            if !inner.isEmpty { read(inner) }
            read("}")
            return
        }
        let word = String(line.prefix { !$0.isWhitespace })
        let rest = line.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
        switch word {
        case "direction": direction = MermaidFlow.Direction(rawValue: rest) ?? direction
        case "note", "Note": isNote = kind == .states && !rest.contains(":")
        case "classDef", "style", "cssClass", "click", "link", "callback", "hide", "scale", "title", "accTitle:",
            "accDescr:", "--":
            break
        default:
            switch kind {
            case .tables: readTable(line)
            case .classes: readClass(line, word: word, rest: rest)
            case .states: readState(line, word: word, rest: rest)
            }
        }
    }

    private mutating func add(_ line: String, to id: String) {
        // Written out first: angle brackets would read as a tag.
        let mark = line.replacingOccurrences(of: "<<", with: "«").replacingOccurrences(of: ">>", with: "»")
        members[id, default: []].append(MermaidIO.words(Self.generic(mark)))
    }

    /// `List~int~` is Mermaid's way to write `List<int>`.
    private static func generic(_ text: String) -> String {
        text.replacingOccurrences(of: "~([^~\\s]+)~", with: "‹$1›", options: .regularExpression)
    }

    @discardableResult
    private mutating func box(_ raw: String, text: String? = nil) -> String {
        let id = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"` "))
        if nodes[id] == nil {
            nodes[id] = MermaidFlow.Node(text: Self.generic(id), rounded: kind == .states, isRecord: kind != .states)
            order.append(id)
        }
        if nodes[id]?.group == nil { nodes[id]?.group = open.last }
        if let text { nodes[id]?.text = MermaidIO.words(text) }
        return id
    }

    /// `name["Shown like this"]`, with or without the label.
    private mutating func labelled(_ raw: String) -> String {
        if let match = Self.match("^([^\\[]+)\\[(.+)\\]$", raw), let id = match[1] { return box(id, text: match[2]) }
        return box(raw)
    }

    private mutating func frame(_ id: String, title: String? = nil) {
        groups.append(MermaidFlow.Group(id: id, title: MermaidIO.words(title ?? id), parent: open.last))
        open.append(groups.count - 1)
    }

    // MARK: tables

    private static let counts = [
        "||": "1", "|o": "0–1", "o|": "0–1", "}|": "1+", "|{": "1+",
        "}o": "many", "o{": "many",
    ]

    private mutating func readTable(_ line: String) {
        let relation =
            "^(\"[^\"]+\"|\\S+)\\s+(\\|\\||\\|o|\\}o|\\}\\|)(--|\\.\\.)(\\|\\||o\\||o\\{|\\|\\{)\\s*(\"[^\"]+\"|[^\\s:]+)\\s*(?::\\s*(.*))?$"
        if let match = Self.match(relation, line), let from = match[1], let to = match[5] {
            var link = MermaidFlow.Link(from: labelled(from), to: labelled(to))
            let count = "\(Self.counts[match[2] ?? ""] ?? "") to \(Self.counts[match[4] ?? ""] ?? "")"
            let words = MermaidIO.words(match[6] ?? "")
            link.text = words.isEmpty ? count : words + "\n" + count
            if match[3] == ".." { link.dash = .dashed }
            links.append(link)
        } else if line.hasSuffix("{") {
            body = labelled(line.dropLast().trimmingCharacters(in: .whitespaces))
        } else if !line.contains(" ") || line.hasSuffix("]") {
            _ = labelled(line)
        }
    }

    // MARK: classes

    private mutating func readClass(_ line: String, word: String, rest: String) {
        if word == "namespace" {
            frame(rest.dropLast(rest.hasSuffix("{") ? 1 : 0).trimmingCharacters(in: .whitespaces))
            return
        }
        if word == "class" {
            let opens = rest.hasSuffix("{")
            let name = rest.dropLast(opens ? 1 : 0).trimmingCharacters(in: .whitespaces)
            let id = labelled(name.components(separatedBy: ":::")[0])
            if opens { body = id }
            return
        }
        if let match = Self.match("^<<(.+)>>\\s+(\\S+)$", line), let mark = match[1], let name = match[2] {
            members[box(name), default: []].insert("«\(mark)»", at: 0)
            return
        }
        let end = "(?:\"([^\"]*)\"\\s*)?"
        let relation =
            "^(`[^`]+`|[\\w~.-]+?)\\s*\(end)(<\\||\\*|o|<|\\(\\))?(--|\\.\\.)(\\|>|\\*|o|>|\\(\\))?\\s*\(end)(`[^`]+`|[\\w~.-]+)\\s*(?::\\s*(.*))?$"
        if let match = Self.match(relation, line), let from = match[1], let to = match[7] {
            var link = MermaidFlow.Link(from: box(from), to: box(to))
            let counts = [match[2], match[6]].compactMap { $0 }.joined(separator: " to ")
            let text = [MermaidIO.words(match[8] ?? ""), counts].filter { !$0.isEmpty }.joined(separator: "\n")
            link.text = text.isEmpty ? nil : text
            link.dash = match[4] == ".." ? .dashed : .solid
            link.startHead = Self.head(match[3])
            link.endHead = Self.head(match[5])
            links.append(link)
        } else if let match = Self.match("^(`[^`]+`|\\S+)\\s*:\\s*(.+)$", line), let name = match[1],
            let member = match[2]
        {
            add(member, to: box(name))
        }
    }

    private static func head(_ mark: String?) -> DrawStyle.Head {
        switch mark {
        case "<|", "|>": .triangle
        case "<", ">": .arrow
        case "*", "o", "()": .dot
        default: .none
        }
    }

    // MARK: states

    private mutating func readState(_ line: String, word: String, rest: String) {
        if word == "state" {
            let opens = rest.hasSuffix("{")
            let name = rest.dropLast(opens ? 1 : 0).trimmingCharacters(in: .whitespaces)
            let alias = Self.match("^\"([^\"]*)\"\\s+as\\s+(\\S+)$", name)
            if opens {
                frame(alias?[2] ?? name, title: alias?[1])
            } else if let match = Self.match("^(\\S+)\\s+<<(\\w+)>>$", name), let id = match[1] {
                box(id, text: match[2] == "choice" ? "?" : match[2])
                if match[2] == "choice" { nodes[id]?.kind = .diamond }
            } else {
                box(alias?[2] ?? name, text: alias?[1])
            }
            return
        }
        if let match = Self.match("^(\\S+)\\s*-->\\s*([^\\s:]+)\\s*(?::\\s*(.*))?$", line), let from = match[1],
            let to = match[2]
        {
            var link = MermaidFlow.Link(from: state(from, isStart: true), to: state(to, isStart: false))
            link.endHead = .arrow
            link.text = match[3].map(MermaidIO.words).flatMap { $0.isEmpty ? nil : $0 }
            links.append(link)
        } else if let match = Self.match("^([^\\s:]+)\\s*:\\s*(.+)$", line), let name = match[1], let text = match[2] {
            add(text, to: state(name, isStart: true))
        } else if !line.contains(" ") {
            _ = state(line, isStart: true)
        }
    }

    /// `[*]` is where its frame begins or ends, depending on the side.
    private mutating func state(_ raw: String, isStart: Bool) -> String {
        let name = raw.components(separatedBy: ":::")[0]
        guard name == "[*]" else {
            // A frame stays a frame when a link names it.
            return groups.contains { $0.id == name } ? name : box(name)
        }
        let id = box("\(isStart ? "start" : "end")-\(open.last ?? -1)", text: isStart ? "Start" : "End")
        nodes[id]?.kind = .ellipse
        return id
    }

    private static func match(_ pattern: String, _ text: String) -> [String?]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
            let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }
}
