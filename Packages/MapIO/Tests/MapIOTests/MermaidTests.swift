import Foundation
import MapCore
import Testing

@testable import MapIO

struct MermaidTests {
    static let system = """
        ```mermaid
        ---
        title: Shop
        ---
        flowchart LR
            %% who starts it
            user([Customer]) -->|HTTPS| lb{{Load balancer}}
            subgraph vpc [Private network]
                lb --> api1[API server 1] & api2["API server 2 (spare)"]
                subgraph data [Data tier]
                    db[(Orders DB)] -. replicates .-> replica[(Read replica)]
                    cache[(Redis)]
                end
                api1 --> db
                api2 --> db
                api1 -- "look up" --> cache
            end
            api1 ==> queue@{ shape: h-cyl, label: "Order events" }
            queue --> mail[Email<br/>worker]:::slow
            mail -.->|bounces| user
            classDef slow fill:#f96;
        ```
        """

    private func words(_ elements: [DrawElement], _ kind: DrawElement.Kind) -> Set<String> {
        Set(elements.filter { $0.kind == kind }.compactMap(\.text))
    }

    private func box(_ element: DrawElement) -> CGRect {
        CGRect(x: element.x, y: element.y, width: element.width, height: element.height)
    }

    @Test func readsShapesLinksAndGroups() throws {
        let elements = try #require(MermaidIO.elements(from: Self.system))
        #expect(words(elements, .cylinder) == ["Orders DB", "Read replica", "Redis"])
        #expect(words(elements, .hexagon) == ["Load balancer"] && words(elements, .queue) == ["Order events"])
        #expect(words(elements, .rectangle) == ["Customer", "API server 1", "API server 2 (spare)", "Email\nworker"])
        #expect(words(elements, .frame) == ["Private network", "Data tier"])
        #expect(words(elements, .arrow) == ["HTTPS", "replicates", "look up", "bounces"])
        let arrows = elements.filter { $0.kind == .arrow }
        #expect(arrows.count == 10)
        let ids = Set(elements.map(\.id))
        #expect(ids.count == elements.count)
        #expect(arrows.allSatisfy { ids.contains($0.start?.target ?? "") && ids.contains($0.end?.target ?? "") })
        #expect(arrows.filter { $0.style.dash == .dashed }.count == 2)
        #expect(arrows.filter { $0.style.strokeWidth == 4 }.count == 1)
    }

    /// No box covers another, and each frame holds its own and no one else.
    @Test(arguments: ["LR", "TD", "RL", "BT"])
    func theLayoutIsClean(direction: String) throws {
        let text = Self.system.replacingOccurrences(of: "flowchart LR", with: "flowchart \(direction)")
        let elements = try #require(MermaidIO.elements(from: text))
        let boxes = elements.filter { $0.kind.isShape && $0.kind != .frame }
        for (index, one) in boxes.enumerated() {
            for other in boxes[(index + 1)...] {
                #expect(!box(one).intersects(box(other)), "\(one.id) covers \(other.id)")
            }
        }
        let inside = [
            "Private network": ["node-lb", "node-api1", "node-api2", "node-db", "node-replica", "node-cache"],
            "Data tier": ["node-db", "node-replica", "node-cache"],
        ]
        for frame in elements where frame.kind == .frame {
            let members = Set(inside[frame.text ?? ""] ?? [])
            for one in boxes {
                if members.contains(one.id) || one.id == "node-lb" && frame.text == "Private network" {
                    #expect(box(frame).contains(box(one)), "\(frame.text ?? "") misses \(one.id)")
                } else {
                    #expect(!box(frame).intersects(box(one)), "\(frame.text ?? "") holds \(one.id)")
                }
            }
        }
        let (first, last) = (
            try #require(boxes.first { $0.id == "node-lb" }), try #require(boxes.first { $0.id == "node-db" })
        )
        switch direction {
        case "LR": #expect(first.x < last.x)
        case "RL": #expect(first.x > last.x)
        case "BT": #expect(first.y > last.y)
        default: #expect(first.y < last.y)
        }
    }

    @Test func readsTheManyWaysToWriteALink() throws {
        let text = """
            graph TD; A-->B; B---C; C-.->D; D==>E; E--xF; F--oG; G<-->H; H-- yes -->I; I---|no|J
            J-.maybe.->K; K==sure==>L; long-name-->under_score; A---->Z; A~~~K
            """
        let elements = try #require(MermaidIO.elements(from: text))
        let arrows = elements.filter { $0.kind == .arrow }
        #expect(arrows.count == 13)
        #expect(words(elements, .arrow) == ["yes", "no", "maybe", "sure"])
        #expect(arrows.map(\.style.endHead).prefix(7) == [.arrow, .none, .arrow, .arrow, .bar, .dot, .arrow])
        #expect(arrows[6].style.startHead == .arrow)
        #expect(words(elements, .rectangle).isSuperset(of: ["long-name", "under_score", "Z"]))
    }

    @Test func unquotedLabelsKeepTheirBrackets() throws {
        let text = """
            flowchart LR
            A[List[int]] e1@--> B[f(x) + a[0]]
            B --> C(g(y)) --> D((h(z)))
            D --> E{is(ok)?} --> F[(db(1))]
            """
        let elements = try #require(MermaidIO.elements(from: text))
        #expect(
            Set(elements.filter { $0.kind != .arrow }.compactMap(\.text)) == [
                "List[int]", "f(x) + a[0]", "g(y)", "h(z)", "is(ok)?", "db(1)",
            ])
        #expect(elements.filter { $0.kind == .arrow }.count == 5)
    }

    @Test func circlesSelfLinksAndLongChainsEnd() throws {
        let round = try #require(MermaidIO.elements(from: "flowchart TD\nA-->B-->C-->A\nA-->A\nB-->A"))
        #expect(round.filter { $0.kind == .arrow }.count == 4)
        let chain = "graph LR\n" + (0..<900).map { "n\($0)-->n\($0 + 1)" }.joined(separator: "\n")
        #expect(MermaidIO.elements(from: chain)?.count == 1801)
    }

    @Test func aLinkMayNameASubgraph() throws {
        let elements = try #require(
            MermaidIO.elements(from: "flowchart TD\nweb --> back\nsubgraph back\napi --> db\nend"))
        let frame = try #require(elements.first { $0.kind == .frame })
        #expect(elements.contains { $0.end?.target == frame.id })
        #expect(words(elements, .rectangle) == ["web", "api", "db"])
    }

    static let login = """
        sequenceDiagram
            autonumber
            actor U as User
            participant W as Web app
            participant S as Auth service
            U->>+W: Sign in
            W->>S: Check password
            alt correct
                S-->>W: Token
                W-->>-U: Welcome
            else wrong
                S--xW: Refused
            end
            Note over W,S: Tokens last an hour
            S->>S: Clean up
        """

    @Test func readsASequence() throws {
        let elements = try #require(MermaidIO.elements(from: Self.login))
        #expect(words(elements, .person) == ["User"] && words(elements, .rectangle) == ["Web app", "Auth service"])
        #expect(words(elements, .text).isSuperset(of: ["Sign in", "Token", "Refused", "wrong", "Clean up"]))
        #expect(words(elements, .frame) == ["alt correct"] && words(elements, .note) == ["Tokens last an hour"])
        let messages = elements.filter { $0.kind == .arrow }
        #expect(messages.count == 6)
        let heights = messages.map(\.y)
        #expect(heights == heights.sorted())
        // The two lifelines the note covers stop at it.
        let note = try #require(elements.first { $0.kind == .note })
        for line in elements where line.id.hasPrefix("life-") && line.x > note.x && line.x < note.x + note.width {
            #expect(line.y + line.height <= note.y || line.y >= note.y + note.height)
        }
    }

    @Test func readsTables() throws {
        let text = """
            erDiagram
                CUSTOMER ||--o{ ORDER : places
                ORDER ||--|{ LINE-ITEM : contains
                CUSTOMER }|..|{ DELIVERY-ADDRESS : uses
                CUSTOMER {
                    int id PK
                    string name "as printed"
                }
                p[Person] { string email }
            """
        let elements = try #require(MermaidIO.elements(from: text))
        #expect(
            words(elements, .arrow) == [
                "places\n1 to many", "contains\n1 to 1+", "uses\n1+ to 1+",
            ])
        let boxes = words(elements, .rectangle)
        #expect(boxes.count == 5 && boxes.isSuperset(of: ["ORDER", "LINE-ITEM", "DELIVERY-ADDRESS"]))
        #expect(
            boxes.contains { $0.hasPrefix("CUSTOMER\n–") && $0.hasSuffix("\nint id PK\nstring name \"as printed\"") })
        #expect(boxes.contains { $0.hasPrefix("Person\n–") && $0.hasSuffix("\nstring email") })
    }

    /// Labels of straight links stay apart where the links meet.
    @Test(arguments: ["TD", "LR"])
    func labelsDoNotCollide(direction: String) throws {
        let text = """
            flowchart \(direction)
            a -->|a rather long label| z
            b -->|another long label| z
            c -->|the third long label| z
            """
        let elements = try #require(MermaidIO.elements(from: text))
        let labels = elements.filter { $0.kind == .arrow }.map { arrow in
            let size = MermaidIO.size(arrow.text ?? "")
            return CGRect(
                x: arrow.x + arrow.width / 2 - size.width * 0.4, y: arrow.y + arrow.height / 2 - size.height * 0.4,
                width: size.width * 0.8, height: size.height * 0.8)
        }
        for (index, one) in labels.enumerated() {
            #expect(!labels[(index + 1)...].contains { $0.intersects(one) })
        }
    }

    @Test func readsClasses() throws {
        let text = """
            classDiagram
                direction LR
                Animal <|-- Duck
                Animal : +int age
                class Duck{
                    +String beakColor
                    +swim() bool
                }
                class Shape { <<interface>> }
                namespace Farm {
                    class Barn["The barn"]
                }
                Barn "1" *-- "many" Animal : houses
                Duck ..> List~int~
                Duck ..|> Shape
            """
        let elements = try #require(MermaidIO.elements(from: text))
        let boxes = words(elements, .rectangle)
        #expect(boxes.count == 5 && boxes.isSuperset(of: ["The barn", "List‹int›"]))
        #expect(boxes.contains { $0.hasSuffix("\n+String beakColor\n+swim() bool") })
        #expect(boxes.contains { $0.hasSuffix("\n«interface»") })
        #expect(words(elements, .frame) == ["Farm"] && words(elements, .arrow) == ["houses\n1 to many"])
        let arrows = elements.filter { $0.kind == .arrow }
        #expect(arrows.map(\.style.startHead) == [.triangle, .dot, .none, .none])
        #expect(arrows.map(\.style.endHead) == [.none, .none, .arrow, .triangle])
        #expect(arrows.map(\.style.dash) == [.solid, .solid, .dashed, .dashed])
    }

    @Test func readsStates() throws {
        let text = """
            stateDiagram-v2
                [*] --> Idle
                Idle --> Working : start
                state Working {
                    [*] --> Busy
                    Busy --> [*]
                }
                state "Broken down" as bad
                Working --> bad : error
                state check <<choice>>
                bad --> check
                check --> Idle : fixed
                check --> [*]
                note right of bad
                    call someone
                end note
                Idle : Waiting for work
            """
        let elements = try #require(MermaidIO.elements(from: text))
        #expect(words(elements, .rectangle) == ["Waiting for work", "Busy", "Broken down"])
        #expect(words(elements, .frame) == ["Working"] && words(elements, .diamond) == ["?"])
        #expect(elements.filter { $0.kind == .ellipse }.count == 4)
        let frame = try #require(elements.first { $0.kind == .frame })
        #expect(elements.contains { $0.end?.target == frame.id && $0.text == "start" })
        #expect(elements.filter { $0.kind == .arrow }.count == 8)
    }

    @Test func otherWordsStayWords() {
        for text in [
            "", "graph theory is fun", "flowchart", "a --> b", "classDiagram", "erDiagram", "pie\n\"a\": 3",
            "graph XY\nA-->B",
            "Notes\n```mermaid\ngraph TD\nA-->B\n```", "```swift\ngraph TD\n```", "sequenceDiagram",
            "```mermaid\ngraph TD\nA-->B\n```\nand\n```mermaid\ngraph TD\nA-->B\n```",
        ] {
            #expect(MermaidIO.elements(from: text) == nil, "\(text)")
        }
    }
}
