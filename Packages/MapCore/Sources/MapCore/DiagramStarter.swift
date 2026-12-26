import Foundation

/// A small ready-made diagram to start from (F-DRW-13). Plain drawings:
/// once inserted, nothing ties them to the starter.
public struct DiagramStarter: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let elements: [DrawElement]

    public static let all: [DiagramStarter] = [
        webApp, microservices, eventPipeline, flowchart, sequence,
    ]

    static let webApp = make("web-app", "Web App") { draw in
        draw.frame("Private network", columns: 2.3...4.2, rows: 0...2)
        draw.box("user", .person, "User", 0, 1)
        draw.box("web", .rectangle, "Web app", 1, 1, "blue")
        draw.box("api", .rectangle, "API server", 2.8, 1, "green")
        draw.box("cache", .queue, "Cache", 4.2, 0.3, "orange")
        draw.box("db", .cylinder, "Database", 4.2, 1.7, "purple")
        draw.arrow("user", "web")
        draw.arrow("web", "api", "HTTPS")
        draw.arrow("api", "cache")
        draw.arrow("api", "db")
    }

    static let microservices = make("microservices", "Microservices") { draw in
        draw.box("client", .person, "Client", 0, 1)
        draw.box("gateway", .hexagon, "API gateway", 1.3, 1, "blue")
        for (row, name) in ["Orders", "Payments", "Users"].enumerated() {
            draw.box(name, .rectangle, name, 2.8, Double(row), "green")
            draw.box(name + "-db", .cylinder, "\(name) DB", 4.1, Double(row), "purple")
            draw.arrow("gateway", name)
            draw.arrow(name, name + "-db")
        }
        draw.arrow("client", "gateway")
    }

    static let eventPipeline = make("event-pipeline", "Event Pipeline") { draw in
        draw.box("app", .rectangle, "App events", 0, 0.4, "blue")
        draw.box("devices", .cloud, "Devices", 0, 1.6, "blue")
        draw.box("stream", .queue, "Event stream", 1.4, 1, "orange")
        draw.box("process", .hexagon, "Processor", 2.8, 1, "green")
        draw.box("store", .cylinder, "Warehouse", 4.2, 0.4, "purple")
        draw.box("alerts", .note, "Alerts", 4.2, 1.6, "yellow")
        draw.arrow("app", "stream")
        draw.arrow("devices", "stream")
        draw.arrow("stream", "process")
        draw.arrow("process", "store")
        draw.arrow("process", "alerts")
    }

    static let flowchart = make("flowchart", "Flowchart") { draw in
        draw.box("start", .ellipse, "Start", 0, 0, "green")
        draw.box("input", .parallelogram, "Read input", 0, 1, "blue")
        draw.box("check", .diamond, "Valid?", 0, 2.2, "yellow", height: 104)
        draw.box("fix", .rectangle, "Ask again", 1.6, 2.2, "orange")
        draw.box("work", .rectangle, "Do the work", 0, 3.6, "blue")
        draw.box("end", .ellipse, "Done", 0, 4.6, "green")
        draw.arrow("start", "input")
        draw.arrow("input", "check")
        draw.arrow("check", "work", "Yes")
        draw.arrow("check", "fix", "No")
        draw.arrow("fix", "input")
        draw.arrow("work", "end")
    }

    static let sequence = make("sequence", "Sequence") { draw in
        for (column, name) in ["Browser", "Server", "Database"].enumerated() {
            draw.box(name, .rectangle, name, Double(column) * 1.3, 0, ["blue", "green", "purple"][column])
            draw.lifeline(Double(column) * 1.3)
        }
        draw.message(0, 1.3, step: 0, "Request")
        draw.message(1.3, 2.6, step: 1, "Query")
        draw.message(2.6, 1.3, step: 2, "Rows", isReply: true)
        draw.message(1.3, 0, step: 3, "Response", isReply: true)
    }

    private static func make(
        _ id: String, _ title: String, _ build: (inout Sketch) -> Void
    ) -> DiagramStarter {
        var sketch = Sketch()
        build(&sketch)
        return DiagramStarter(id: id, title: title, elements: sketch.elements)
    }

    /// Places shapes on a loose grid of columns and rows.
    private struct Sketch {
        var elements: [DrawElement] = []
        private let cell = (width: 190.0, height: 120.0)
        private let size = (width: 140.0, height: 70.0)
        private let text = DrawStyle(fontSize: 18)
        private var seed: Int { elements.count * 7919 + 17 }

        mutating func box(
            _ id: String, _ kind: DrawElement.Kind, _ words: String, _ column: Double, _ row: Double,
            _ fill: String? = nil, height: Double? = nil
        ) {
            let person = kind == .person
            let width = person ? 70 : size.width
            let height = height ?? (person ? 96 : size.height)
            var style = text
            style.fill = fill
            elements.append(
                DrawElement(
                    id: id, kind: kind, x: column * cell.width - width / 2, y: row * cell.height - height / 2,
                    width: width, height: height, text: words, style: style, seed: seed))
        }

        mutating func arrow(
            _ from: String, _ to: String, _ label: String? = nil, route: DrawStyle.Route = .straight
        ) {
            var style = text
            style.route = route
            style.fontSize = 16
            func center(_ id: String) -> ModelOffset {
                elements.first { $0.id == id }.map {
                    ModelOffset(x: $0.x + $0.width / 2, y: $0.y + $0.height / 2)
                } ?? ModelOffset(x: 0, y: 0)
            }
            var arrow = DrawElement(
                kind: .arrow, text: label, style: style, seed: seed,
                start: DrawBinding(target: from), end: DrawBinding(target: to))
            arrow.setPoints([center(from), center(to)])
            elements.append(arrow)
        }

        mutating func frame(_ title: String, columns: ClosedRange<Double>, rows: ClosedRange<Double>) {
            var style = text
            style.align = .left
            style.dash = .dashed
            elements.append(
                DrawElement(
                    kind: .frame, x: columns.lowerBound * cell.width - 20,
                    y: rows.lowerBound * cell.height - 60,
                    width: (columns.upperBound - columns.lowerBound) * cell.width + 120,
                    height: (rows.upperBound - rows.lowerBound) * cell.height + 100,
                    text: title, style: style, seed: seed))
        }

        mutating func lifeline(_ column: Double) {
            var style = text
            style.dash = .dashed
            style.endHead = .none
            var line = DrawElement(kind: .line, style: style, seed: seed)
            let x = column * cell.width
            line.setPoints([ModelOffset(x: x, y: size.height / 2), ModelOffset(x: x, y: 380)])
            elements.append(line)
        }

        mutating func message(
            _ from: Double, _ to: Double, step: Int, _ label: String, isReply: Bool = false
        ) {
            var style = text
            style.fontSize = 16
            style.dash = isReply ? .dashed : .solid
            var arrow = DrawElement(kind: .arrow, text: label, style: style, seed: seed)
            let y = 100 + Double(step) * 70
            arrow.setPoints([
                ModelOffset(x: from * cell.width, y: y), ModelOffset(x: to * cell.width, y: y),
            ])
            elements.append(arrow)
        }
    }
}
