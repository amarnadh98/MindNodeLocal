import AppKit
import CanvasKit
import MapCore
import MapRender

/// The ⏎/⌫/⇥/⎋/⌘↑/⌘↓-owning outline view (F-OUT-3). Claims the
/// structural keys via `performKeyEquivalent` so the menu's canvas
/// equivalents (⇥ "Add Child", ⏎ "Add Sibling Below", ⌫ "Delete", ⎋
/// "Deselect"…) never fire while a row is selected; the in-cell editor
/// does the same while a session is open (the same pattern as
/// CanvasKit's `EditingTextView`).
@MainActor
final class OutlineView: NSOutlineView {
    weak var host: OutlineViewController?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if host?.performStructuralKey(with: event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if host?.performArrowNavigation(with: event) == true { return }
        if host?.performStructuralKey(with: event) == true { return }
        if host?.performTypeSelect(with: event) == true { return }
        super.keyDown(with: event)
    }
}

/// The outline pane (F-OUT-2/6): an `NSOutlineView` — SPEC §11.6's
/// fully accessible alternative — bound to the document's `MapStore`.
/// It is another VIEW on the same model: every mutation goes through
/// the store as one `MapCommand` (built by the pure `OutlineCommands`
/// in CanvasKit, headless-tested there); this controller never
/// mutates the model directly.
///
/// Disclosure is `node.folded` (one source of truth, F-LAY-14):
/// expanding a row performs `setFolded(id, false)` and collapsing
/// performs `setFolded(id, true)`; a reload mirrors the model's fold
/// state back onto the triangles. Selection is synced both ways with
/// the canvas through the window controller.
@MainActor
final class OutlineViewController: NSViewController {
    let outlineView = OutlineView()
    let dataSource = OutlineDataSource()

    /// The host supplies the live document (the store's owner).
    var documentProvider: (() -> MapDocument?)?
    /// The host supplies the live scene, so first-level row order
    /// follows the map's clockwise visual order (F-OUT-2).
    var sceneProvider: (() -> CanvasScene?)?
    /// Row selection changed by outline interaction (not programmatic
    /// sync); the window controller mirrors it onto the canvas.
    var onSelectionChange: ((Set<String>) -> Void)?
    /// The document's image-thumbnail lookup (the shared media store).
    var thumbnailProvider: ((String) -> CGImage?)?
    /// The clock the due chips read (injected for deterministic tests).
    var nowProvider: (() -> Date)?

    /// The persisted display options (F-OUT-5), re-read on every reload
    /// so the menu's toggle can never leave two views disagreeing.
    var options: OutlineOptions = OutlinePreferences.options

    /// The live open-tasks scope (nil = filter off), computed once per
    /// reload for the datasource's fast path.
    var openTaskScope: Set<String>?
    /// Decoration values for the displayed rows (the shared canvas
    /// value), rebuilt per reload.
    var decorationsByID: [String: NodeDecorations] = [:]
    /// The current row projection (type-select and depths read it).
    var displayedRows: [OutlineRow] = []
    /// Per-row height memo keyed by the row's node id; each entry holds
    /// the full height signature, so an unchanged row hits the cache
    /// across reloads and a changed one is re-measured once. There is no
    /// single "current width" to compare against — the content width
    /// varies by depth — so the width lives IN the signature.
    var heightCache: [String: HeightEntry] = [:]
    /// The previous projection + node contents, for the incremental
    /// reload (only changed rows are reloaded when the tree is stable).
    var previousRows: [OutlineRow] = []
    var previousContent: [String: Node] = [:]
    var previousOptions: OutlineOptions?

    /// The per-row heights were last measured against this width; a
    /// change invalidates them (F-OUT-5 re-wrap). Nil until the view
    /// has a real width (first show).
    var lastMeasuredWidth: CGFloat?
    /// Width observers were installed once (`loadView`).
    var observesOutlineWidth = false
    /// A recalculation is already queued for this runloop turn.
    var isHeightRecalculationScheduled = false

    /// Nodes a just-performed insert created. The open-tasks filter
    /// keeps them visible even when they are not open tasks, until the
    /// filter is toggled or an unrelated reload happens (ADR-0047).
    var filterAllowance: Set<String> = []
    /// The reload caused by the insert itself must not expire the
    /// allowance (the drop would vanish in the same breath).
    var allowanceAwaitingInsertReload = false

    /// Type-select state (F-OUT-6): the letters typed since the last
    /// pause and when the last one arrived.
    var typeSelectBuffer = ""
    var lastTypeSelectTime: TimeInterval = 0
    static let typeSelectWindow: TimeInterval = 0.8

    /// One row's height memo — the signature covers every input that
    /// can change the wrapped height (the title, the note preview, the
    /// fixed image block, the task mark's leading width, the due chip's
    /// measured width, the tags/indicators, the display options and the
    /// row's content width, which already encodes its depth).
    struct HeightEntry {
        let signature: HeightSignature
        let height: CGFloat
    }

    struct HeightSignature: Hashable {
        let title: NodeTitle
        let note: String?
        let hasImage: Bool
        let taskMark: TaskMark?
        let due: DueDateBadge?
        let tags: [TagPill]
        let options: OutlineOptions
        let width: CGFloat
    }

    /// The open in-cell editing session's row, if any (F-OUT-3).
    /// Internal setter: the session logic lives in
    /// OutlineTextEditor.swift's extension.
    var editingRowID: String?
    /// The session's live draft, preserved across reloads.
    var editingDraft: NodeTitle?
    /// The session's text view (re-embedded on every reload).
    var editingTextView: OutlineTextView?

    /// True while a reload mirrors model state onto the view, so the
    /// view's own change notifications never emit commands (loops).
    var isSyncingViewToModel = false
    /// The map changed while this pane was out of sight; see
    /// `DocumentWindowController.refreshOutline()`.
    var isStale = false

    /// First-level sides from the live scene; see `sideOf(_:)`.
    private var sceneSides: [String: SidePin] = [:]
    /// Cached row depths (for the indent guides), rebuilt per reload.
    var rowDepths: [String: Int] = [:]

    var store: MapStore? { documentProvider?()?.store }
    var model: MapModel? { store?.model }
    var isEditing: Bool { editingRowID != nil }

    static let titleFont = NSFont.systemFont(ofSize: 13)
    static let rowHeight: CGFloat = 24
    /// The per-level indent the row views' guides are drawn at.
    static let indentPerLevel: CGFloat = 16

    /// What an outline without rows says.
    let emptyHint = NSTextField(labelWithString: "")

    init() {
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func loadView() {
        let scroll = NSScrollView()
        outlineView.host = self
        dataSource.controller = self
        outlineView.dataSource = dataSource
        outlineView.delegate = dataSource

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("outline.title"))
        column.width = 360
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outlineView.rowHeight = Self.rowHeight
        outlineView.rowSizeStyle = .custom
        outlineView.usesAutomaticRowHeights = false
        outlineView.indentationPerLevel = Self.indentPerLevel
        outlineView.selectionHighlightStyle = .regular
        outlineView.registerForDraggedTypes([OutlineDataSource.rowType] + CanvasView.dropTypes)
        outlineView.draggingDestinationFeedbackStyle = .regular

        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.borderType = .noBorder
        view = scroll
        installEmptyHint(in: scroll)
        installWidthObservers()
    }

    /// The first show reaches its real width here: heights measured
    /// while the view was zero-wide were deferred, so measure them now
    /// (and re-wrap after any pane resize, see +Layout).
    override func viewDidLayout() {
        super.viewDidLayout()
        layoutEmptyHint()
        scheduleRowHeightRecalculation()
    }

    // MARK: sides (F-OUT-2: the map's actual visual order)

    /// The side of a first-level child as the MAP shows it: the live
    /// scene's branch direction wins; nodes without a branch (no scene
    /// yet, or a folded-away row) fall back to the pinned `side`, then
    /// to the right. Deeper levels are never permuted.
    func sideOf(_ id: String) -> SidePin? {
        if let sceneSide = sceneSides[id] { return sceneSide }
        return model?.nodes[id]?.side ?? .right
    }

    func refreshSceneSides() {
        var sides: [String: SidePin] = [:]
        for branch in sceneProvider?()?.branches ?? [] {
            sides[branch.childID] = branch.direction == .left ? .left : .right
        }
        sceneSides = sides
    }

    // MARK: selection (F-OUT-1: synced both ways)

    func selectedRowIDs() -> Set<String> {
        var result: Set<String> = []
        for row in outlineView.selectedRowIndexes {
            if let id = outlineView.item(atRow: row) as? String {
                result.insert(id)
            }
        }
        return result
    }

    /// The row's rect in the outline view — the map's `viewRect(of:)`
    /// equivalent, so content popovers (Media, Note) can anchor to the
    /// selected row while the canvas is not in the window (⌘2).
    func viewRect(of id: String) -> NSRect? {
        let row = outlineView.row(forItem: id)
        guard row >= 0 else { return nil }
        outlineView.scrollRowToVisible(row)
        guard let rowView = outlineView.rowView(atRow: row, makeIfNecessary: true) else {
            return nil
        }
        let rect = outlineView.convert(rowView.bounds, from: rowView)
        return NSRect(
            x: rect.minX, y: rect.minY, width: max(rect.width, 40), height: rect.height)
    }

    func selectRows(ids: Set<String>) {
        var indexes = IndexSet()
        for row in 0..<outlineView.numberOfRows {
            if let id = outlineView.item(atRow: row) as? String, ids.contains(id) {
                indexes.insert(row)
            }
        }
        isSyncingViewToModel = true
        outlineView.selectRowIndexes(indexes, byExtendingSelection: false)
        isSyncingViewToModel = false
        if let row = indexes.first {
            outlineView.scrollRowToVisible(row)
        }
    }

    /// The canvas selection moved; mirror it here (guarded so the
    /// outline's own change notification doesn't bounce back).
    func setSelectionFromCanvas(_ ids: Set<String>) {
        guard !isSyncingViewToModel else { return }
        guard let model else { return }
        selectRows(ids: ids.filter { model.nodes[$0] != nil })
    }

    func outlineSelectionDidChange(to ids: Set<String>) {
        guard !isSyncingViewToModel else { return }
        onSelectionChange?(ids)
    }

    // MARK: command plumbing (every action = one MapCommand = one undo step)

    /// Performs `action` through the store and applies its focus:
    /// selects the focus row, and re-enters editing where the gesture
    /// ends inside a session (merge: caret at the text junction,
    /// split: the fresh row).
    func perform(_ action: OutlineAction?, then followUp: ((OutlineAction) -> Void)? = nil) {
        guard let action, let store else { return }
        // Recorded BEFORE the command: the store applies synchronously
        // and its change notification reloads this outline, so the
        // allowance must already hold the node ids that reload projects
        // (F-OUT-5, ADR-0047 → "recently inserted").
        allowInsertedNodes(from: action.command)
        do {
            try store.perform(action.command)
        } catch {
            return
        }
        selectRows(ids: [action.focus])
        followUp?(action)
    }

    // MARK: gestures (F-OUT-3)

    /// ⏎: new row below (or split at the caret while editing).
    func newRowBelowSelection() {
        guard let model, let id = primarySelectedRowID() else { return }
        let title = model.nodes[id]?.title ?? NodeTitle(text: "")
        splitRow(id: id, caret: (title.text as NSString).length, draft: title)
    }

    func splitRow(id: String, caret: Int, draft: NodeTitle) {
        guard let model,
            let action = OutlineCommands.splitCommand(id: id, caret: caret, draft: draft, in: model)
        else { return }
        // The split's grouped command already carries the draft as the
        // head's editText; the session ends without a separate commit.
        teardownEditor()
        perform(action) { [weak self] _ in
            self?.beginEditing(rowID: action.focus, caret: 0)
        }
    }

    /// ⌫: merge with the row displayed above.
    func mergeSelection() {
        guard let model, let id = primarySelectedRowID() else { return }
        mergeRow(id: id, draft: model.nodes[id]?.title ?? NodeTitle(text: ""))
    }

    func mergeRow(id: String, draft: NodeTitle) {
        guard let model,
            let action = OutlineCommands.mergeCommand(id: id, draft: draft, in: model, sideOf: sideOf)
        else { return }
        teardownEditor()
        perform(action) { [weak self] split in
            if let junction = split.caret {
                self?.beginEditing(rowID: action.focus, caret: junction)
            }
        }
    }

    /// ⇥: indent under the previous displayed sibling.
    func indentSelection() {
        guard let id = primarySelectedRowID() else { return }
        commitEditingSession()
        perform(OutlineCommands.indentCommand(id: id, in: model ?? MapModel.emptyDocument(), sideOf: sideOf))
    }

    /// ⇧⇥: outdent one level (the model's `promote`).
    func outdentSelection() {
        guard let id = primarySelectedRowID() else { return }
        commitEditingSession()
        perform(OutlineCommands.outdentCommand(id: id, in: model ?? MapModel.emptyDocument()))
    }

    /// ⌘↑/⌘↓: move one displayed slot (F-OUT-3).
    func moveSelection(downward: Bool) {
        guard let id = primarySelectedRowID() else { return }
        commitEditingSession()
        perform(
            OutlineCommands.moveCommand(
                id: id, downward: downward, in: model ?? MapModel.emptyDocument(), sideOf: sideOf))
    }

    /// ⌥⌘←/⌥⌘→: fold/unfold — the SAME `setFolded` the map performs.
    func foldSelection(folded: Bool) {
        guard let id = primarySelectedRowID() else { return }
        commitEditingSession()
        perform(OutlineCommands.foldCommand(id: id, folded: folded, in: model ?? MapModel.emptyDocument()))
    }

    /// ⎋ / F2: toggle text editing vs row selection (F-OUT-3).
    func beginEditingSelection() {
        guard let id = primarySelectedRowID() else { return }
        beginEditing(rowID: id, selectAllText: true)
    }

    func primarySelectedRowID() -> String? {
        guard let row = outlineView.selectedRowIndexes.first else { return nil }
        return outlineView.item(atRow: row) as? String
    }

    // MARK: forwarded view notifications (OutlineDataSource is the
    // single delegate and hands the item-level ones here)

    func outlineViewItemDidChange(expanded: Bool, id: String) {
        guard !isSyncingViewToModel else { return }
        perform(OutlineCommands.foldCommand(id: id, folded: !expanded, in: model ?? MapModel.emptyDocument()))
    }

    func outlineViewSelectionDidChange() {
        guard !isSyncingViewToModel else { return }
        outlineSelectionDidChange(to: selectedRowIDs())
    }
}
