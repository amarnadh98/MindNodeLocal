import Foundation

/// How every node below the root draws, map-wide (ADR-0050): all boxes,
/// or all text on a branch-colored line. `nil` in `ThemePatch.nodeLook`
/// keeps the theme's own per-level mix.
public enum NodeLook: String, Codable, Sendable, CaseIterable {
    case boxes
    case lines
}

public struct ThemePatch: Codable, Sendable, Hashable {
    public var canvasColor: String?
    public var paletteColors: [String]?
    public var baseFont: String?
    /// F-STY-8's rainbow-branches toggle as a document-level override
    /// of the theme's own setting: `nil` = the theme's value, `false` =
    /// every branch uses palette color 0, `true` = each level-1 branch
    /// takes the next palette color. New in formatVersion 4 (optional;
    /// v3 files decode with `nil`).
    public var rainbowBranches: Bool?
    /// The map-wide Boxes/Lines choice (ADR-0050). New in formatVersion
    /// 7 (optional; older files decode with `nil` and keep their look).
    public var nodeLook: NodeLook?

    public init(
        canvasColor: String? = nil,
        paletteColors: [String]? = nil,
        baseFont: String? = nil,
        rainbowBranches: Bool? = nil,
        nodeLook: NodeLook? = nil
    ) {
        self.canvasColor = canvasColor
        self.paletteColors = paletteColors
        self.baseFont = baseFont
        self.rainbowBranches = rainbowBranches
        self.nodeLook = nodeLook
    }
}

public struct ThemeSelection: Codable, Sendable, Hashable {
    public var id: String
    public var overrides: ThemePatch?

    public init(id: String = "paper", overrides: ThemePatch? = nil) {
        self.id = id
        self.overrides = overrides
    }
}

public enum AppearanceMode: String, Codable, Sendable {
    case auto
    case light
    case dark
}

public enum Arrowheads: String, Codable, Sendable, CaseIterable {
    case none
    case start
    case end
    case both
}

public enum ConnectionLineStyle: String, Codable, Sendable, CaseIterable {
    case curve
    case straight
}

/// Per-connection and per-boundary style overrides (F-REL-1/F-REL-2).
/// Boundaries reuse this record on disk (any boundary-only field is
/// ignored by a connection and vice versa):
///
/// - `color`: the connection stroke, or the boundary's stroke tint.
/// - `width`, `dash`: the stroke.
/// - `arrowheads`, `lineStyle`: connections only (`lineStyle` also picks
///   a boundary's outline shape: `.curve` = organic).
/// - `fillColor`, `padding`: boundaries only — the fill tint and the
///   outline's padding around the member frames. New in formatVersion 5
///   (ADR-0040).
public struct ConnectionStyle: Codable, Sendable, Hashable {
    public var color: String?
    public var width: Double?
    public var dash: Bool?
    public var arrowheads: Arrowheads?
    public var lineStyle: ConnectionLineStyle?
    /// The boundary fill tint (10% alpha applied at render time).
    public var fillColor: String?
    /// The boundary outline's padding around its members, in points.
    public var padding: Double?

    public init(
        color: String? = nil,
        width: Double? = nil,
        dash: Bool? = nil,
        arrowheads: Arrowheads? = nil,
        lineStyle: ConnectionLineStyle? = nil,
        fillColor: String? = nil,
        padding: Double? = nil
    ) {
        self.color = color
        self.width = width
        self.dash = dash
        self.arrowheads = arrowheads
        self.lineStyle = lineStyle
        self.fillColor = fillColor
        self.padding = padding
    }
}

public struct Connection: Codable, Sendable, Hashable {
    public var id: String
    public var from: String
    public var to: String
    public var label: String?
    public var control: ModelOffset?
    public var style: ConnectionStyle?

    public init(
        id: String,
        from: String,
        to: String,
        label: String? = nil,
        control: ModelOffset? = nil,
        style: ConnectionStyle? = nil
    ) {
        self.id = id
        self.from = from
        self.to = to
        self.label = label
        self.control = control
        self.style = style
    }
}

public struct Boundary: Codable, Sendable, Hashable {
    public var id: String
    public var nodes: [String]
    public var title: String?
    public var style: ConnectionStyle?

    public init(id: String, nodes: [String], title: String? = nil, style: ConnectionStyle? = nil) {
        self.id = id
        self.nodes = nodes
        self.title = title
        self.style = style
    }
}

public struct Summary: Codable, Sendable, Hashable {
    public var id: String
    public var parent: String
    public var range: [String]
    public var node: String

    public init(id: String, parent: String, range: [String], node: String) {
        self.id = id
        self.parent = parent
        self.range = range
        self.node = node
    }
}

public struct Tag: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var color: String

    public init(id: String, name: String, color: String) {
        self.id = id
        self.name = name
        self.color = color
    }
}

public struct FieldDef: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var kind: String

    public init(id: String, name: String, kind: String) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

public struct SlideCamera: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var scale: Double

    public init(x: Double = 0, y: Double = 0, scale: Double = 1) {
        self.x = x
        self.y = y
        self.scale = scale
    }
}

public struct Slide: Codable, Sendable, Hashable {
    public var id: String
    public var title: String?
    public var camera: SlideCamera?
    public var folded: [String]?
    public var focus: [String]?
    public var dimOthers: Bool?
    public var build: [String]?
    public var notes: String?

    public init(
        id: String,
        title: String? = nil,
        camera: SlideCamera? = nil,
        folded: [String]? = nil,
        focus: [String]? = nil,
        dimOthers: Bool? = nil,
        build: [String]? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.title = title
        self.camera = camera
        self.folded = folded
        self.focus = focus
        self.dimOthers = dimOthers
        self.build = build
        self.notes = notes
    }
}

public struct Presentation: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var slides: [Slide]

    public init(id: String, name: String, slides: [Slide] = []) {
        self.id = id
        self.name = name
        self.slides = slides
    }
}

public struct StudySettings: Codable, Sendable, Hashable {
    public var newPerDay: Int
    public var retention: Double

    public init(newPerDay: Int = 20, retention: Double = 0.9) {
        self.newPerDay = newPerDay
        self.retention = retention
    }
}

public enum ViewMode: String, Codable, Sendable {
    case map
    case outline
    case sideBySide
}

public struct ViewState: Codable, Sendable, Hashable {
    public var camera: SlideCamera
    public var selection: [String]
    public var mode: ViewMode

    public init(camera: SlideCamera = SlideCamera(), selection: [String] = [], mode: ViewMode = .map) {
        self.camera = camera
        self.selection = selection
        self.mode = mode
    }
}

public struct SavedFilter: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var query: String

    public init(id: String, name: String, query: String) {
        self.id = id
        self.name = name
        self.query = query
    }
}

public struct MapModel: Codable, Sendable, Hashable {
    public var formatVersion: Int
    public var docID: String
    public var title: String?
    public var theme: ThemeSelection?
    public var appearance: AppearanceMode?
    public var roots: [String]
    public var nodes: [String: Node]
    public var connections: [Connection]?
    public var boundaries: [Boundary]?
    public var summaries: [Summary]?
    public var tags: [Tag]?
    public var fieldDefs: [FieldDef]?
    public var presentations: [Presentation]?
    public var studySettings: StudySettings?
    public var view: ViewState?
    public var filters: [SavedFilter]?
    /// Per-document AI policy (SPEC §12, F-AI-1): optional so pre-v3
    /// files decode unchanged (nil = no restriction). Mutations go
    /// through `MapCommand.setAIPolicy`.
    public var ai: DocumentAIPolicy?
    /// Free-form shapes, arrows, ink and text, back to front (ADR-0049).
    /// Mutations go through `MapCommand.setDrawings`.
    public var drawings: [DrawElement]?

    public init(
        formatVersion: Int = ArborFormat.formatVersion,
        docID: String = UUID().uuidString,
        title: String? = nil,
        theme: ThemeSelection? = nil,
        appearance: AppearanceMode = .auto,
        roots: [String] = [],
        nodes: [String: Node] = [:],
        connections: [Connection]? = nil,
        boundaries: [Boundary]? = nil,
        summaries: [Summary]? = nil,
        tags: [Tag]? = nil,
        fieldDefs: [FieldDef]? = nil,
        presentations: [Presentation]? = nil,
        studySettings: StudySettings? = nil,
        view: ViewState? = nil,
        filters: [SavedFilter]? = nil,
        ai: DocumentAIPolicy? = nil,
        drawings: [DrawElement]? = nil
    ) {
        self.formatVersion = formatVersion
        self.docID = docID
        self.title = title
        self.theme = theme
        self.appearance = appearance
        self.roots = roots
        self.nodes = nodes
        self.connections = connections
        self.boundaries = boundaries
        self.summaries = summaries
        self.tags = tags
        self.fieldDefs = fieldDefs
        self.presentations = presentations
        self.studySettings = studySettings
        self.view = view
        self.filters = filters
        self.ai = ai
        self.drawings = drawings
    }

    public static func emptyDocument(docID: String = UUID().uuidString) -> MapModel {
        MapModel(docID: docID)
    }

    /// The smallest palette index (≥ 0) not used by `parentID`'s existing
    /// children (ADR-0009): the index a **new** level-1 node takes, so a
    /// fresh branch always gets an unused color instead of stealing a
    /// sibling's. Deterministic and pure.
    public func nextPaletteIndex(forChildOf parentID: String) -> Int {
        let used = Set((nodes[parentID]?.children ?? []).compactMap { nodes[$0]?.paletteIndex })
        var candidate = 0
        while used.contains(candidate) {
            candidate += 1
        }
        return candidate
    }

    /// The palette index a creation command gives a fresh `node` under
    /// `parent` (ADR-0009): a payload that already carries an index
    /// (duplication, paste) keeps it; a new level-1 node — any child of
    /// a root — takes the next unused index; everything else stays nil.
    public func createdPaletteIndex(for node: Node, parent: String?) -> Int? {
        guard node.paletteIndex == nil, let parent, roots.contains(parent) else {
            return node.paletteIndex
        }
        return nextPaletteIndex(forChildOf: parent)
    }
}

extension MapModel {
    /// The model's own spelling of a node id, matched case-insensitively.
    /// F-REL-5 links (and the Concept Index) lowercase both ids, while
    /// model ids are upper-case UUID strings — so a link's node id is
    /// resolved through this before it reaches the canvas. Nil when no
    /// node matches.
    public func nodeID(matching reference: String) -> String? {
        if nodes[reference] != nil { return reference }
        let needle = reference.lowercased()
        return nodes.keys.first { $0.lowercased() == needle }
    }
}
