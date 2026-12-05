import Foundation

/// One level-1 node's persistent palette index assignment (ADR-0009).
/// `index: nil` clears the stored index, returning the node to
/// positional fallback.
public struct PaletteIndexAssignment: Sendable, Equatable, Hashable {
    public let id: String
    public let index: Int?

    public init(id: String, index: Int?) {
        self.id = id
        self.index = index
    }
}

/// The sort keys F-EDT-11's Sort Children action offers (SPEC §6.1
/// Move: "Sort alphabetically ⌃⌥⌘A"); every key is a stable sort, so
/// equal elements keep their document order.
public enum ChildSortKey: String, Sendable, CaseIterable {
    case alphabetical
    case taskState
    case tag
}

/// Where an inserted subtree top attaches: under `parent` at `index`, or as
/// a root at `index` when `parent` is nil.
public struct InsertionAnchor: Sendable, Equatable, Hashable {
    public let id: String
    public let parent: String?
    public let index: Int

    public init(id: String, parent: String?, index: Int) {
        self.id = id
        self.parent = parent
        self.index = index
    }
}

/// Identifies ONE note editing session for undo coalescing (F-CNT-1,
/// F-DOC-2). The note surfaces mint a token when a session opens and
/// pass it with every `setNote` commit; the store coalesces consecutive
/// `setNote`s only when their tokens are equal. An unrelated `setNote`
/// — Find & Replace, an AI summary, automation — passes no token, so it
/// can never merge into (or with) an open note session.
public struct NoteEditSessionToken: Hashable, Sendable {
    private let raw: UUID

    public init() {
        raw = UUID()
    }
}

/// A reversible mutation of a `MapModel` (SPEC §11.1: every change to a map
/// goes through a `MapCommand` with an inverse). Commands are self-contained
/// values: they carry everything needed to apply **and** to invert, so undo
/// and redo are exact. `inverse(in:)` must be evaluated against the model
/// **before** `apply(to:)` runs — that pair is what the document registers
/// with its `UndoManager`.
///
/// Commands are pure structure: they never stamp `modified`/`modifiedBy`;
/// the applying layer records authorship.
public indirect enum MapCommand: Sendable, Equatable {
    /// Creates `node` as a child of `parent`, inserted at `index` (nil
    /// appends; out-of-range indexes clamp).
    case addChild(parent: String, index: Int?, node: Node)
    /// Creates `node` as a sibling of `anchor`, above or below it.
    case addSibling(anchor: String, before: Bool, node: Node)
    /// Creates `node` between `anchor` and its parent, taking the anchor's
    /// slot among its siblings (F-EDT-1: ⌥⇥).
    case insertParent(anchor: String, node: Node)
    /// Creates `node` as a new root, inserted at `index` (nil appends).
    case addRoot(index: Int?, node: Node)
    /// Deletes the subtrees rooted at `ids` (F-EDT-4). The inverse snapshots
    /// everything it removes.
    case deleteSubtrees(ids: [String])
    /// Deletes `id` only, promoting its children into its slot (F-EDT-4:
    /// ⌥⌫).
    case deleteNodePromotingChildren(id: String)
    /// Replaces the title of `id` (F-EDT-7).
    case editText(id: String, title: NodeTitle)
    /// Replaces the Markdown note of `id` (F-CNT-1; find & replace,
    /// F-FOC-3, reaches notes through this command so it is one
    /// undoable step like every other mutation).
    case setNote(id: String, note: String?)
    /// Moves `id`'s subtree to `parent` at `index`; `nil` parent makes it a
    /// root (F-EDT-5). Moving a node into its own subtree throws.
    case moveNode(id: String, parent: String?, index: Int)
    /// Moves `id` among its siblings by `delta` (F-EDT-6: ⌘↑/⌘↓).
    case reorderSibling(id: String, delta: Int)
    /// Promotes `id` one level: becomes the sibling after its parent
    /// (F-EDT-6: ⌘←).
    case promote(id: String)
    /// Demotes `id`: becomes the last child of its previous sibling
    /// (F-EDT-6: ⌘→).
    case demote(id: String)
    /// Detaches `id`'s subtree into a new root (F-EDT-6: ⇧⌘D).
    case detach(id: String)
    /// Inserts pre-generated node snapshots wholesale (the inverse of
    /// deletions, and the payload of duplication).
    case insertSubtrees(mapping: [String: Node], anchors: [InsertionAnchor])
    /// Applies `commands` in order as one undoable step. The inverse undoes
    /// them in reverse.
    case group(name: String, commands: [MapCommand])
    /// Sets the document's pinned side of a root child (F-LAY-1).
    case setSide(id: String, side: SidePin?)
    /// Sets an explicit user pin (F-EDT-11 Pin Side): the side plus the
    /// `sidePinned` flag together, so Balance Map leaves the node alone
    /// (SPEC §9). `side == nil` is Automatic and clears the flag. The
    /// exact inverse restores both.
    case setSidePin(id: String, side: SidePin?, pinned: Bool)
    /// Repartitions each listed root's children between the two sides by
    /// subtree extent (F-EDT-11, SPEC §9): user-pinned children keep
    /// their side, free children join the lighter side in document
    /// order. The exact inverse restores every child's pre-state side
    /// and pin flag.
    case balanceRoots(roots: [String])
    /// Replaces `parent`'s child order with `order` — F-EDT-11's Sort
    /// Children (alphabetical / task state / tag; the key only picks the
    /// order, the command carries it). `order` must be a permutation of
    /// the current children. The exact inverse restores the pre-state
    /// order.
    case sortChildren(parent: String, order: [String])
    /// Clears the manual offset of every node in `ids` (F-EDT-11's
    /// Reset Position, ⌃⌘R, SPEC §6.1). The exact inverse restores each
    /// node's stored offset.
    case resetOffsets(ids: [String])
    /// Sets the folded flag of `id` (F-LAY-14).
    case setFolded(id: String, folded: Bool)
    /// Sets the manual offset of `id` (F-LAY-11). `nil` clears it.
    case setOffset(id: String, offset: ModelOffset?)
    /// Replaces the whole connection list. The delete commands use this to
    /// strip references to removed nodes, and their inverses use it to
    /// restore them.
    case setConnections(_ connections: [Connection]?)
    /// Replaces the whole boundary list (see `setConnections`).
    case setBoundaries(_ boundaries: [Boundary]?)
    /// Replaces the whole summary list (see `setConnections`).
    case setSummaries(_ summaries: [Summary]?)
    /// Adds `connection` (F-REL-1), or replaces the existing connection
    /// with the same id — the fine-grained creation/edit path, so one
    /// connection never rewinds the whole list on undo.
    case addConnection(_ connection: Connection)
    /// Removes the connection with `id` (⌫ on a selected connection);
    /// a no-op when the id is absent.
    case removeConnection(id: String)
    /// Replaces the whole connection value carrying `id` — the
    /// label/control/style edit path (one connection, one undo step).
    case editConnection(id: String, connection: Connection)
    /// Adds `boundary` (F-REL-2), or replaces the existing boundary with
    /// the same id.
    case addBoundary(_ boundary: Boundary)
    /// Removes the boundary with `id`; a no-op when absent.
    case removeBoundary(id: String)
    /// Replaces the whole boundary value carrying `id` (title/style).
    case editBoundary(id: String, boundary: Boundary)
    /// Adds `summary` (F-REL-3), or replaces the existing summary with
    /// the same id.
    case addSummary(_ summary: Summary)
    /// Removes the summary with `id`; a no-op when absent.
    case removeSummary(id: String)
    /// Assigns persistent branch palette indices (F-STY-8 "Recolor
    /// Branches", ADR-0009). Each assignment sets `paletteIndex` — `nil`
    /// clears it back to positional fallback. Exact inverse: the inverse
    /// snapshots the pre-state's values.
    case recolorBranches(assignments: [PaletteIndexAssignment])
    /// Sets the document's theme id (F-STY-3/F-STY-4), preserving any
    /// stored theme overrides. `nil` clears the selection back to the
    /// default theme.
    case setTheme(id: String?)
    /// Sets the document's appearance override (F-STY-6): auto follows
    /// the system, light/dark pin the variant the document renders and
    /// exports in. The exact inverse snapshots the pre-state.
    case setAppearance(mode: AppearanceMode)
    /// Replaces the whole theme selection — id **and** overrides —
    /// wholesale (F-STY-8's rainbow toggle and any future theme
    /// editing build on it). `nil` = no selection (default theme).
    /// Total and exactly invertible by snapshot, so the narrower
    /// `setTheme`/`setThemeOverrides` commands route their inverses
    /// through it.
    case setThemeSelection(ThemeSelection?)
    /// Replaces the document's stored theme overrides (F-STY-8's
    /// rainbow toggle; later the theme editor), keeping the selected
    /// theme id. On a document with no stored selection it creates one
    /// for the default theme (the toggle must work on fresh maps).
    /// `nil` clears the overrides.
    case setThemeOverrides(overrides: ThemePatch?)
    /// Merges `patch` into every listed node's stored style patch
    /// (F-STY-2): fields the patch sets overwrite, fields it leaves
    /// `nil` survive. One command over any number of nodes is one undo
    /// step. The inverse restores each node's exact pre-state patch.
    case setStyle(ids: [String], patch: NodeStylePatch)
    /// Resets the listed style keys on every listed node back to the
    /// theme's values (F-STY-3 "Reset to theme"); `keys: nil` clears
    /// the whole patch. One command over any number of nodes is one
    /// undo step.
    case resetStyle(ids: [String], keys: [NodeStyleKey]?)
    /// Sets the structure override of `id`'s subtree (F-LAY-1…4,
    /// SPEC §5.3: structure is inherited until overridden). `nil`
    /// returns to the inherited/default structure. The canvas resolves
    /// a root's structure for its whole tree.
    case setStructure(id: String, structure: String?)
    /// Replaces the whole presentation list (M6, F-PRE-2/3). Every
    /// slide-authoring action (add/reorder/duplicate/rename/delete
    /// slide, notes, build orders, presentation create/rename/delete)
    /// performs ONE grouped replacement with a meaningful name — one
    /// undo step — and the inverse restores the pre-action list
    /// exactly, `nil` included.
    case setPresentations(_ presentations: [Presentation]?)
    /// Replaces one node's whole study section (F-STD-1/3/6: the deck
    /// flag, the card policy, the per-card FSRS states). The host builds
    /// the next `NodeStudy` from the current one (toggling the deck,
    /// marking a card, writing a grade — ADR-0015); the inverse snapshots
    /// the pre-state whole, so the restore is exact. `study: nil` removes
    /// the section. `name` is the undo-menu action name ("Make Study
    /// Deck", "Mark Card", "Grade Card").
    case setStudy(name: String, id: String, study: NodeStudy?)
    /// Sets the external link of a node (SPEC §8.2 `node.link`) — an
    /// `x-arbor://…` deep link (Concept Index "Link these", F-LIB-4) or
    /// a web/file URL (F-CNT-4). `nil` clears it.
    case setLink(id: String, link: String?)
    /// Replaces the document's AI policy object (SPEC §12, F-AI-1). The
    /// exact inverse snapshots the pre-state. `nil` clears the policy.
    case setAIPolicy(policy: DocumentAIPolicy?)
    /// Sets the document's explicit title (F-EDT-14, F-AI-4 suggest
    /// title). `nil` clears it, returning to the root-derived name.
    case setTitle(_ title: String?)
    /// Turns every node in `ids` into a task (or not) — F-TSK-1's
    /// ⇧⌘T, one undo step for the whole multi-selection.
    case setTask(ids: [String], isTask: Bool)
    /// Marks every task in `ids` done/open (F-TSK-1's ⌃⌘T). Nodes
    /// without a task are untouched.
    case setTaskDone(ids: [String], done: Bool)
    /// Replaces `id`'s task due date / priority / repeat rule
    /// (F-TSK-3). Requires the node to be a task.
    case setTaskDetails(id: String, due: String?, priority: Int?, repeat: String?)
    /// Replaces `id`'s whole task value — the snapshot primitive the
    /// other task commands' inverses are built from.
    case setTaskValue(id: String, task: NodeTask?)
    /// Replaces the document's tag definitions wholesale (F-TAG-1
    /// create/rename/recolor, and one half of delete). Like
    /// `setConnections`, the exact inverse is the pre-state snapshot.
    case setTags(_ tags: [Tag]?)
    /// Assigns (or removes) `tagID` on every node in `ids` (F-TAG-1)
    /// — one undo step for the whole multi-selection.
    case toggleTag(ids: [String], tagID: String, assigned: Bool)
    /// Replaces `id`'s tag assignment list — the snapshot primitive
    /// `toggleTag`'s inverse is built from.
    case setNodeTags(id: String, tags: [String]?)
    /// Replaces `id`'s image (F-CNT-2): the asset filename inside the
    /// package, the display size and the placement around the title.
    /// `nil` removes the image.
    case setImage(id: String, image: NodeImage?)
    /// Replaces `id`'s marker token list (F-CNT-3) — `sf:<name>`,
    /// `emoji:<char>`, `sticker:<id>` per SPEC §8.2. `nil` clears.
    case setMarkers(id: String, markers: [String]?)
    /// Replaces `id`'s file attachments (F-CNT-7), stored in the
    /// package's `assets/`. `nil` clears.
    case setAttachments(id: String, attachments: [Attachment]?)
    /// Sets or clears `id`'s source anchor (F-CNT-8): a URL plus an
    /// optional page, timestamp and quoted excerpt. `nil` clears.
    case setSource(id: String, source: SourceRef?)
    /// Sets or clears the LaTeX flag on `id`'s title (F-CNT-5): the
    /// title text is the LaTeX source, rendered as math when on.
    /// `nil` clears back to plain text.
    case setMath(id: String, math: Bool?)
    /// Replaces the document's saved filters (F-TAG-3) — one undoable
    /// snapshot like `setPresentations`.
    case setFilters(_ filters: [SavedFilter]?)

    /// A short, user-facing name for the undo menu (F-DOC-2: "Undo Add
    /// Node"). Localized when the UI layer lands.
    public var displayName: String {
        switch self {
        case .addChild, .addSibling, .insertParent, .addRoot: "Add Node"
        case .deleteSubtrees, .deleteNodePromotingChildren: "Delete Node"
        case .editText: "Edit Text"
        case .setNote: "Edit Note"
        case .moveNode, .reorderSibling, .promote, .demote, .detach: "Move Node"
        case .insertSubtrees: "Duplicate Node"
        case .group(let name, _): name
        case .setSide, .setSidePin: "Pin Side"
        case .balanceRoots: "Balance Map"
        case .sortChildren: "Sort Children"
        case .resetOffsets: "Reset Position"
        case .setFolded: "Fold Node"
        case .setOffset: "Move Node"
        case .setConnections, .setBoundaries, .setSummaries: "Delete Node"
        case .addConnection: "Add Connection"
        case .editConnection: "Edit Connection"
        case .removeConnection: "Delete Connection"
        case .addBoundary: "Add Boundary"
        case .editBoundary: "Edit Boundary"
        case .removeBoundary: "Delete Boundary"
        case .addSummary: "Add Summary"
        case .removeSummary: "Delete Summary"
        case .recolorBranches: "Recolor Branches"
        case .setTheme, .setThemeOverrides, .setThemeSelection: "Set Theme"
        case .setStyle: "Set Style"
        case .resetStyle: "Reset Style"
        case .setAppearance: "Set Appearance"
        case .setStructure: "Set Layout"
        case .setPresentations: "Edit Slides"
        case .setStudy(let name, _, _): name
        case .setLink: "Set Link"
        case .setAIPolicy: "AI Policy"
        case .setTitle: "Rename Document"
        case .setTask: "Toggle Task"
        case .setTaskDone(_, let done): done ? "Complete Task" : "Reopen Task"
        case .setTaskDetails, .setTaskValue: "Task Details"
        case .setTags: "Edit Tags"
        case .toggleTag, .setNodeTags: "Tag"
        case .setImage: "Set Image"
        case .setMarkers: "Set Marker"
        case .setAttachments: "Attach File"
        case .setSource: "Set Source"
        case .setMath: "Set Math"
        case .setFilters: "Save Filter"
        }
    }

    /// True when `nextForward` continues the edit session `previousForward`
    /// started, so the undo manager should coalesce instead of pushing a
    /// new entry (F-DOC-2: typing coalesces into one undo per edit
    /// session; F-CNT-1: a note session's idle commits do the same until
    /// the host closes it).
    public static func continuesEdit(previousForward: MapCommand, nextForward: MapCommand) -> Bool {
        continuesEdit(
            previousForward: previousForward, nextForward: nextForward,
            previousSession: nil, nextSession: nil)
    }

    /// Token-aware form of `continuesEdit`. A `setNote` coalesces only
    /// when BOTH commits belong to the same explicit note editing
    /// session; a nil token (Find & Replace, AI, automation) always
    /// registers its own undo step. `editText` keeps its node-scoped
    /// coalescing (the overlay title editor owns its session implicitly).
    public static func continuesEdit(
        previousForward: MapCommand,
        nextForward: MapCommand,
        previousSession: NoteEditSessionToken?,
        nextSession: NoteEditSessionToken?
    ) -> Bool {
        switch (previousForward, nextForward) {
        case (.setNote(let previousID, _), .setNote(let nextID, _)):
            guard let previousSession, let nextSession else { return false }
            return previousID == nextID && previousSession == nextSession
        case (.editText(let previousID, _), .editText(let nextID, _)):
            return previousID == nextID
        default:
            return false
        }
    }

    /// Builds a duplication of `id`'s subtree with fresh ids, inserted as
    /// the next sibling (or next root). The returned `insertSubtrees`
    /// command's inverse deletes the copy. The copy gets fresh timestamps
    /// and no inherited review state — a duplicate is a new node, not a
    /// clone of the original's study history. It also drops any Reminders
    /// link (`task.reminderID`, ADR-0048): two nodes claiming one reminder
    /// would ping-pong every sync pass, so the copy is a new task that
    /// earns its own reminder on the next pass.
    public static func duplicate(id: String, in model: MapModel) throws -> MapCommand {
        guard let node = model.nodes[id] else {
            throw ArborError.commandFailure("missing node \(id)")
        }
        var mapping: [String: Node] = [:]
        let now = Date()

        func copy(_ nodeID: String, parent: String?) -> String {
            let newID = UUID().uuidString
            var snapshot = model.nodes[nodeID]!
            snapshot.id = newID
            snapshot.parent = parent
            snapshot.created = now
            snapshot.modified = now
            // A copied link would make two nodes fight over one reminder.
            if snapshot.task?.reminderID != nil {
                snapshot.task?.reminderID = nil
            }
            if var study = snapshot.study {
                // A duplicate is a new node, not a clone of the study
                // history: the whole scheduling state goes (ADR-0015).
                study.fsrs = nil
                study.fsrsByCard = nil
                snapshot.study = study
            }
            snapshot.children = model.nodes[nodeID]!.children.map { copy($0, parent: newID) }
            mapping[newID] = snapshot
            return newID
        }

        let rootCopy = copy(id, parent: nil)
        var rootSnapshot = mapping[rootCopy]!
        rootSnapshot.parent = node.parent
        mapping[rootCopy] = rootSnapshot
        if let parentID = node.parent {
            let slot = model.nodes[parentID]?.children.firstIndex(of: id) ?? 0
            return .insertSubtrees(
                mapping: mapping, anchors: [InsertionAnchor(id: rootCopy, parent: parentID, index: slot + 1)])
        }
        let rootIndex = model.roots.firstIndex(of: id) ?? model.roots.count
        return .insertSubtrees(
            mapping: mapping, anchors: [InsertionAnchor(id: rootCopy, parent: nil, index: rootIndex + 1)])
    }

    /// Builds the F-STY-8 "Recolor Branches" action for one root: each
    /// level-1 child takes the next child's persistent palette index
    /// (the last wraps to the first), a pure rotation of the stored
    /// values. Nodes without a stored index contribute `nil`, their
    /// positional fallback. The inverse (a snapshot of the pre-state)
    /// is exact.
    public static func recolorBranches(rootID: String, in model: MapModel) -> MapCommand {
        let children = model.nodes[rootID]?.children ?? []
        let values = children.map { model.nodes[$0]?.paletteIndex }
        let assignments = children.enumerated().map { position, childID in
            let rotated = children.isEmpty ? nil : values[(position + 1) % children.count]
            return PaletteIndexAssignment(id: childID, index: rotated)
        }
        return .recolorBranches(assignments: assignments)
    }

    /// Builds F-EDT-11's Balance Map action for every root where a
    /// re-partition would move at least one non-user-pinned child.
    /// §9's partition runs over the free children only: a child the user
    /// pinned with Pin Side keeps its side (and its pin flag), while a
    /// child that an earlier Balance placed has `sidePinned == nil` and
    /// is free to move again. Returns nil when nothing would change, so
    /// a no-op never registers an empty undo step and the menu item
    /// disables honestly.
    public static func balanceMap(in model: MapModel) -> MapCommand? {
        var extents: [String: Int] = [:]
        let roots = model.roots.filter { rootID in
            let children = model.nodes[rootID]?.children ?? []
            guard children.count >= 2 else { return false }
            let partition = balancedSides(
                childIDs: children, in: model, memo: &extents)
            return freeChildIDs(children, in: model).contains {
                model.nodes[$0]?.side != partition[$0]
            }
        }
        return roots.isEmpty ? nil : .balanceRoots(roots: roots)
    }

    /// Whether Balance would change anything (F-EDT-11): a root with at
    /// least two children and a free child that is not already on the
    /// side the partition assigns. A no-op pass is reported as
    /// unavailable rather than registering an empty undo step.
    public static func canBalance(in model: MapModel) -> Bool {
        balanceMap(in: model) != nil
    }

    /// The root children Balance may move: everyone except an explicit
    /// user pin (`sidePinned == true`).
    static func freeChildIDs(_ childIDs: [String], in model: MapModel) -> [String] {
        childIDs.filter { model.nodes[$0]?.sidePinned != true }
    }

    /// §9's greedy partition for one root: explicit user pins start on
    /// their side and contribute their subtree extent to that side's
    /// running total; the free children then join the lighter side in
    /// document order (left on a tie). Balance-assigned sides are not
    /// pins, so a second run after new branches re-partitions them.
    static func balancedSides(
        childIDs: [String], in model: MapModel, memo: inout [String: Int]
    ) -> [String: SidePin] {
        var leftTotal = 0
        var rightTotal = 0
        var result: [String: SidePin] = [:]
        for childID in childIDs where model.nodes[childID]?.sidePinned == true {
            guard let side = model.nodes[childID]?.side else { continue }
            result[childID] = side
            let extent = subtreeRowExtent(childID, in: model, memo: &memo)
            if side == .left {
                leftTotal += extent
            } else {
                rightTotal += extent
            }
        }
        for childID in freeChildIDs(childIDs, in: model) {
            let extent = subtreeRowExtent(childID, in: model, memo: &memo)
            if leftTotal <= rightTotal {
                result[childID] = .left
                leftTotal += extent
            } else {
                result[childID] = .right
                rightTotal += extent
            }
        }
        return result
    }

    /// Builds one F-EDT-11 Sort Children command for `parent`. Returns
    /// nil when the parent is unknown, has fewer than two children, or
    /// the key's order already matches — a sort that moves nothing must
    /// not register an undo step. The sort is stable (equal keys keep
    /// document order).
    public static func sortChildren(
        parent: String, key: ChildSortKey, in model: MapModel
    ) -> MapCommand? {
        guard let node = model.nodes[parent], node.children.count > 1 else { return nil }
        let order = sortedChildIDs(node.children, key: key, in: model)
        guard order != node.children else { return nil }
        return .sortChildren(parent: parent, order: order)
    }

    /// Builds F-EDT-11's Reset Position action for the ids that still
    /// carry a manual offset. Returns nil when none does.
    public static func resetPosition(ids: [String], in model: MapModel) -> MapCommand? {
        var seen = Set<String>()
        let targets = ids.filter { id in
            guard seen.insert(id).inserted else { return false }
            return model.nodes[id]?.offset != nil
        }
        return targets.isEmpty ? nil : .resetOffsets(ids: targets)
    }

    /// Builds one F-EDT-11 Pin Side action over the root children in
    /// `ids` whose side (or pin state) differs from `side` (`nil` =
    /// automatic). Pinning records an explicit user pin that Balance Map
    /// respects; Automatic clears it. Returns nil when no selected node
    /// is a root child or nothing changes.
    public static func pinSide(
        ids: [String], side: SidePin?, in model: MapModel
    ) -> MapCommand? {
        var seen = Set<String>()
        let pinned = side != nil
        let targets = ids.filter { id in
            guard seen.insert(id).inserted, isRootChild(id, in: model) else { return false }
            return model.nodes[id]?.side != side
                || (model.nodes[id]?.sidePinned == true) != pinned
        }
        guard !targets.isEmpty else { return nil }
        return .group(
            name: "Pin Side",
            commands: targets.map { .setSidePin(id: $0, side: side, pinned: pinned) })
    }

    /// True when `id` is a direct child of a root — the nodes a pinned
    /// side applies to (F-LAY-1, SPEC §9). A root itself never carries
    /// one.
    public static func isRootChild(_ id: String, in model: MapModel) -> Bool {
        guard let parentID = model.nodes[id]?.parent else { return false }
        return model.nodes[parentID]?.parent == nil
    }

    /// The stable order `key` gives `children`. Alphabetical sorts by the
    /// title (case- and diacritic-insensitive); task state puts open
    /// tasks first, then non-tasks, then done tasks; tag sorts by the
    /// first assigned tag's name with untagged nodes last. Equal keys
    /// keep document order.
    static func sortedChildIDs(
        _ children: [String], key: ChildSortKey, in model: MapModel
    ) -> [String] {
        let indexed = children.enumerated().map { (id: $0.element, position: $0.offset) }
        return indexed.sorted { lhs, rhs in
            let comparison = compareChildren(lhs.id, rhs.id, key: key, in: model)
            if comparison != 0 { return comparison < 0 }
            return lhs.position < rhs.position
        }.map(\.id)
    }

    private static func compareChildren(
        _ lhs: String, _ rhs: String, key: ChildSortKey, in model: MapModel
    ) -> Int {
        switch key {
        case .alphabetical:
            return compareFolded(title(of: lhs, in: model), title(of: rhs, in: model))
        case .taskState:
            let left = taskStateRank(model.nodes[lhs]?.task)
            let right = taskStateRank(model.nodes[rhs]?.task)
            return left == right ? 0 : (left < right ? -1 : 1)
        case .tag:
            let left = firstTagName(of: lhs, in: model)
            let right = firstTagName(of: rhs, in: model)
            switch (left, right) {
            case (nil, nil): return 0
            case (nil, _): return 1
            case (_, nil): return -1
            case (let left?, let right?): return compareFolded(left, right)
            }
        }
    }

    private static func compareFolded(_ lhs: String, _ rhs: String) -> Int {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let left = lhs.folding(options: options, locale: Locale(identifier: "en_US_POSIX"))
        let right = rhs.folding(options: options, locale: Locale(identifier: "en_US_POSIX"))
        if left == right { return 0 }
        return left < right ? -1 : 1
    }

    private static func title(of id: String, in model: MapModel) -> String {
        model.nodes[id]?.title.text ?? ""
    }

    /// Open tasks first (actionable), then non-tasks, then completed
    /// tasks — the grouping users read a "by task state" sort as.
    private static func taskStateRank(_ task: NodeTask?) -> Int {
        guard let task else { return 1 }
        return task.done ? 2 : 0
    }

    private static func firstTagName(of id: String, in model: MapModel) -> String? {
        guard let tagID = model.nodes[id]?.tags?.first else { return nil }
        return model.tags?.first(where: { $0.id == tagID })?.name ?? tagID
    }
}
