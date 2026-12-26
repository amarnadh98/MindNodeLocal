import MapCore

/// What the pointer does on the canvas (ADR-0049). `.select` is the
/// ordinary mind-map pointer; everything else draws.
public enum DrawTool: Hashable, Sendable {
    case select
    case hand
    case shape(DrawElement.Kind)
    case line
    case arrow
    case pen
    case text
    case eraser

    /// Every tool in palette order.
    public static let all: [DrawTool] =
        [.select, .hand]
        + [
            .rectangle, .ellipse, .diamond, .hexagon, .parallelogram, .cylinder, .queue, .cloud, .document,
            .person, .frame,
        ].map(DrawTool.shape)
        + [.arrow, .line, .pen, .text, .shape(.note), .eraser]

    public var title: String {
        switch self {
        case .select: "Select"
        case .hand: "Hand"
        case .line: "Line"
        case .arrow: "Arrow"
        case .pen: "Pen"
        case .text: "Text"
        case .eraser: "Eraser"
        case .shape(let kind): Self.title(of: kind)
        }
    }

    public static func title(of kind: DrawElement.Kind) -> String {
        switch kind {
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .diamond: "Diamond"
        case .hexagon: "Hexagon"
        case .parallelogram: "Parallelogram"
        case .cylinder: "Database"
        case .queue: "Queue"
        case .cloud: "Cloud"
        case .document: "Document"
        case .person: "Person"
        case .note: "Sticky Note"
        case .frame: "Frame"
        case .image: "Picture"
        case .line: "Line"
        case .arrow: "Arrow"
        case .pen: "Pen Stroke"
        case .text: "Text"
        }
    }

    public var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .hand: "hand.raised"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .pen: "pencil.and.scribble"
        case .text: "textformat"
        case .eraser: "eraser"
        case .shape(let kind):
            switch kind {
            case .rectangle: "rectangle"
            case .ellipse: "circle"
            case .diamond: "diamond"
            case .hexagon: "hexagon"
            case .parallelogram: "skew"
            case .cylinder: "cylinder"
            case .queue: "cylinder.split.1x2"
            case .cloud: "cloud"
            case .document: "doc"
            case .person: "person"
            case .note: "note"
            case .frame: "rectangle.dashed"
            case .image: "photo"
            case .line, .arrow, .pen, .text: "square"
            }
        }
    }

    /// The single-letter shortcut, live while no mind-map node is
    /// selected (typing on a selected node renames it).
    public var key: String? {
        switch self {
        case .select: "v"
        case .hand: "h"
        case .shape(.rectangle): "r"
        case .shape(.ellipse): "o"
        case .shape(.diamond): "d"
        case .shape(.cylinder): "b"
        case .shape(.queue): "q"
        case .shape(.cloud): "c"
        case .shape(.person): "u"
        case .shape(.note): "n"
        case .shape(.frame): "f"
        case .shape: nil
        case .arrow: "a"
        case .line: "l"
        case .pen: "p"
        case .text: "t"
        case .eraser: "e"
        }
    }

    public static func tool(forKey key: String) -> DrawTool? {
        all.first { $0.key == key }
    }
}
