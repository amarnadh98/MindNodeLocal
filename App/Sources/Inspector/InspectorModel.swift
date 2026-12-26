import AppKit
import Combine
import Foundation
import MapCore
import MapRender

/// The inspector's observable state (F-STY-2/3/4/6/8, F-LAY-12): a
/// snapshot of the selection's stored style patches, the selection's
/// root-tree structure, plus document-level theme and app-level
/// spacing/canvas state, refreshed after every model or selection
/// change. Mutations never touch the model here — they go out through
/// the pane controller's closures as one `MapStore` command each (SPEC
/// §11.3).
@MainActor
final class InspectorModel: ObservableObject {
    enum Tab: String, CaseIterable {
        case style
        case layout
        case theme
        case canvas
    }

    struct SelectedNode: Identifiable, Hashable {
        let id: String
        let level: Int
        let storedPatch: NodeStylePatch?
        /// What is on the canvas now, theme included.
        var shown = NodeStylePatch()

        func value<T>(_ pick: (NodeStylePatch) -> T?) -> T? { storedPatch.flatMap(pick) ?? pick(shown) }
    }

    /// Which kind of thing the Style tab is editing (F-STY-2's
    /// context-aware contract): nodes, a connection, a boundary, or
    /// nothing.
    enum SelectionKind: Equatable {
        case none
        case nodes
        case connection
        case boundary
    }

    // MARK: selection snapshot

    @Published var tab: Tab = .style
    @Published var selectedNodes: [SelectedNode] = []
    /// The selected connections (F-REL-1). The Style tab shows the
    /// connection section whenever this is non-empty; edits apply to
    /// every selected connection in one undo step.
    @Published var selectedConnections: [Connection] = []
    /// The selected boundaries (F-REL-2), same contract.
    @Published var selectedBoundaries: [Boundary] = []

    // MARK: layout state (F-LAY-12, the selection's root tree)

    /// The id of the selected node's root (the tree a structure choice
    /// applies to — the canvas resolves structure per root).
    @Published var structureRootID: String?
    /// The root's stored structure override; `nil` = the default
    /// balanced mind map.
    @Published var structureOverride: String?

    // MARK: theme state

    @Published var themeID: String = BuiltInThemes.defaultID
    @Published var appearance: AppearanceMode = .auto
    /// `nil` = the theme's own rainbow setting (F-STY-8).
    @Published var rainbowOverride: Bool?
    /// The map-wide Boxes/Lines choice (ADR-0050); `nil` = the theme's mix.
    @Published var nodeLook: NodeLook?
    /// The document's stored canvas-color override, if any (the Canvas
    /// pane's picker; `nil` = the theme's color).
    @Published var canvasColorOverride: String?
    /// The id currently hovered in the theme grid (view-only preview).
    @Published var previewedThemeID: String?
    @Published var defaultThemeID: String = BuiltInThemes.newDocumentDefaultID

    // MARK: app-level rows the Canvas pane mirrors

    @Published var showsTagPills = true
    @Published var showsMinimap = true
    @Published var showsContextualBar = true

    // MARK: spacing (F-LAY-12, user-level)

    @Published var spacingPreset = 1
    @Published var customSiblingGap: Double?
    @Published var customLevelGap: Double?

    var selectedIDs: [String] { selectedNodes.map(\.id) }
    var hasSelection: Bool { !selectedNodes.isEmpty }
    var selectionIncludesRoot: Bool { selectedNodes.contains { $0.level == 0 } }
    var selectionCount: Int { selectedNodes.count }

    /// The context the Style tab renders: a relation selection wins
    /// over a (now-empty) node selection, as the canvas keeps the two
    /// exclusive.
    var selectionKind: SelectionKind {
        if !selectedConnections.isEmpty { return .connection }
        if !selectedBoundaries.isEmpty { return .boundary }
        return hasSelection ? .nodes : .none
    }

    /// The single connection whose values the controls show (nil for
    /// none or a multi-connection selection).
    var selectedConnection: Connection? {
        selectedConnections.count == 1 ? selectedConnections[0] : nil
    }

    /// The single boundary whose values the controls show.
    var selectedBoundary: Boundary? {
        selectedBoundaries.count == 1 ? selectedBoundaries[0] : nil
    }

    /// One patch for a single-node selection; nil for none/multi (the
    /// Style tab reads per-field values through `value/mixed` below).
    var singlePatch: NodeStylePatch? {
        selectedNodes.count == 1 ? selectedNodes[0].storedPatch : nil
    }

    /// The value all selected nodes show, their own or the theme's; nil
    /// when they differ (or the selection is empty).
    func value<T: Equatable>(_ key: NodeStyleKey, _ pick: (NodeStylePatch) -> T?) -> T? {
        var shared: T?
        var seen = false
        for node in selectedNodes {
            guard let value = node.value(pick) else { return nil }
            if seen, value != shared { return nil }
            shared = value
            seen = true
        }
        return shared
    }

    /// True when the selected nodes show *different* values for
    /// `key` — the inspector shows the field as "Mixed".
    func isMixed<T: Equatable>(_ key: NodeStyleKey, _ pick: (NodeStylePatch) -> T?) -> Bool {
        var values: [T?] = []
        for node in selectedNodes {
            values.append(node.value(pick))
        }
        let set = Set(values.map { $0.map { "\($0)" } ?? "<nil>" })
        return set.count > 1
    }

    /// True when some selected nodes carry the override and others do
    /// not (presence mixing, no values needed).
    func isPresenceMixed(_ key: NodeStyleKey) -> Bool {
        let flags = selectedNodes.map { $0.storedPatch?.hasOverride(key) == true }
        return Set(flags).count > 1
    }

    /// True when every selected node carries an override for `key`
    /// (the dot + "Reset to theme" affordance, F-STY-3).
    func isOverridden(_ key: NodeStyleKey) -> Bool {
        guard !selectedNodes.isEmpty else { return false }
        return selectedNodes.allSatisfy { $0.storedPatch?.hasOverride(key) == true }
    }

    // MARK: Box or Line (ADR-0037)

    /// The selection's Box|Line state: each node's stored shape
    /// override's class, else the theme's level shape; `nil` when the
    /// selection is empty or mixed. Built-in themes never vary level
    /// shapes between appearances; the light scheme reads the shape.
    var selectionShapeClass: Bool? {
        var classes: Set<Bool> = []
        for node in selectedNodes {
            let shape =
                node.storedPatch?.shape
                ?? BuiltInThemes.theme(id: themeID)
                .applyingDocumentOverrides(ThemePatch(nodeLook: nodeLook))
                .light.levels.style(forLevel: node.level).shape
            classes.insert(shape.drawsBackground)
        }
        return classes.count == 1 ? classes.first : nil
    }

    /// True when the selection's Box|Line state disagrees with the
    /// theme's level styles — the segmented row lights no segment.
    var selectionShapeClassMixed: Bool {
        guard !selectedNodes.isEmpty else { return false }
        return selectionShapeClass == nil
    }

    // MARK: mutation closures (wired by the pane controller)

    var onStylePatch: ((NodeStylePatch) -> Void)?
    var onResetKeys: (([NodeStyleKey]?) -> Void)?
    /// One connection style pick; `nil` clears the overrides. Applies
    /// to every selected connection in one undo step.
    var onConnectionStyle: ((ConnectionStyle?) -> Void)?
    /// One connection label commit (trimmed; empty clears).
    var onConnectionLabel: ((String) -> Void)?
    /// One boundary style pick; `nil` clears the overrides.
    var onBoundaryStyle: ((ConnectionStyle?) -> Void)?
    /// One boundary title commit (trimmed; empty clears).
    var onBoundaryTitle: ((String) -> Void)?
    var onStructure: ((String?) -> Void)?
    var onApplyTheme: ((String) -> Void)?
    var onPreviewTheme: ((String?) -> Void)?
    var onRainbowToggle: ((Bool) -> Void)?
    var onRecolorBranches: (() -> Void)?
    var onAppearance: ((AppearanceMode?) -> Void)?
    var onDefaultTheme: ((String) -> Void)?
    var onCanvasColor: ((String?) -> Void)?
    var onSpacingPreset: ((Int) -> Void)?
    var onCustomGaps: ((Double?, Double?) -> Void)?
    var onShowsTagPills: ((Bool) -> Void)?
    var onShowsMinimap: ((Bool) -> Void)?
    var onNodeLook: ((NodeLook?) -> Void)?
    var onShowsContextualBar: ((Bool) -> Void)?
}
