import Foundation
import MapCore

/// Turns Mermaid text — the diagrams in READMEs and documentation — into
/// drawings (ADR-0052). Flowcharts, sequence, class, state and database
/// diagrams; anything else is not recognised, so pasting it stays pasting words.
public enum MermaidIO {
    /// The drawing `text` describes, or nil when it is not a diagram we read.
    public static func elements(from text: String) -> [DrawElement]? {
        guard text.utf8.count < 200_000 else { return nil }
        var lines = statements(text)
        guard let first = lines.first else { return nil }
        lines.removeFirst()
        if first == "sequenceDiagram" {
            return MermaidSequence(lines).elements()
        }
        let records: [String: MermaidRecords.Kind] = [
            "erDiagram": .tables, "classDiagram": .classes, "classDiagram-v2": .classes, "stateDiagram": .states,
            "stateDiagram-v2": .states,
        ]
        let flow: MermaidFlow
        let words = first.split(separator: " ")
        if let kind = records[first] {
            flow = MermaidRecords(lines, kind: kind).flow
        } else if let head = words.first, head == "graph" || head == "flowchart", words.count <= 2,
            let direction = words.count == 2 ? MermaidFlow.Direction(rawValue: words[1].uppercased()) : .down
        {
            flow = MermaidFlow(lines, direction: direction)
        } else {
            return nil
        }
        guard !flow.nodes.isEmpty, flow.nodes.count <= 1000 else { return nil }
        return MermaidLayout(flow).elements()
    }

    /// The text without its code fence, front matter and comments, one
    /// statement each.
    private static func statements(_ text: String) -> [String] {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        if let open = lines.first, open.hasPrefix("```") {
            // Only a text that is one block: a whole document is not a diagram.
            guard open.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased() == "mermaid",
                lines.count > 2, lines.last == "```",
                !lines.dropFirst().dropLast().contains(where: { $0.hasPrefix("```") })
            else { return [] }
            lines = Array(lines.dropFirst().dropLast())
        }
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            lines.removeSubrange(...end)
        }
        return lines.filter { !$0.hasPrefix("%%") }.flatMap(split).filter { !$0.isEmpty }
    }

    /// Statements may share a line, parted by semicolons outside quotes
    /// and entities such as `#quot;`.
    private static func split(_ line: String) -> [String] {
        var parts = [""]
        var isQuoted = false
        for character in line {
            if character == "\"" { isQuoted.toggle() }
            let isEntity = parts[parts.count - 1].range(of: "[#&][A-Za-z0-9]+$", options: .regularExpression) != nil
            if character == ";", !isQuoted, !isEntity {
                parts.append("")
            } else {
                parts[parts.count - 1].append(character)
            }
        }
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// A label as plain words.
    static func words(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.count > 1, text.hasPrefix("\""), text.hasSuffix("\"") { text = String(text.dropFirst().dropLast()) }
        for (pattern, plain) in [
            ("<br\\s*/?>|\\\\n", "\n"), ("</?[A-Za-z][^>]*>", ""), ("fa[bsrl]?:fa-[a-z0-9-]+\\s*", ""),
            ("\\*\\*|`", ""), ("#quot;|&quot;", "\""), ("#35;", "#"), ("#lt;|&lt;", "<"), ("#gt;|&gt;", ">"),
            ("#amp;|&amp;", "&"),
        ] {
            text = text.replacingOccurrences(of: pattern, with: plain, options: .regularExpression)
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Breaks long lines at spaces, so boxes stay box-shaped.
    static func wrapped(_ text: String, at limit: Int = 22) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            var rows = [""]
            for word in line.split(separator: " ") {
                if rows[rows.count - 1].isEmpty {
                    rows[rows.count - 1] = String(word)
                } else if rows[rows.count - 1].count + word.count < limit {
                    rows[rows.count - 1] += " " + word
                } else {
                    rows.append(String(word))
                }
            }
            return rows.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    /// Roughly the room words take in the hand-drawn font at 20 pt.
    static func size(_ text: String) -> CGSize {
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
        return CGSize(width: Double(rows.map(\.count).max() ?? 0) * 11, height: Double(max(rows.count, 1)) * 26)
    }
}
