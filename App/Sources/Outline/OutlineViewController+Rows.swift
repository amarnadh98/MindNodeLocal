import AppKit
import CanvasKit
import MapCore
import MapRender

/// The outline's row projection, decoration/height caches and
/// type-select (F-OUT-5/6), split out of `OutlineViewController` to
/// keep its class body under the lint budget. Everything here is still
/// one view over the same `MapStore`; the controller's gesture and
/// command code stays in the main file.
extension OutlineViewController {
    // MARK: reload (the store changed, or the pane is about to show)

    /// Rebuilds rows from the store's model, mirroring fold state,
    /// repairing the selection and re-embedding an open editing
    /// session's editor. When the tree and options are unchanged only
    /// the rows whose node actually changed are reloaded (5k-node maps
    /// stay responsive); row heights are memoized per content
    /// signature, so an unchanged row is never re-measured.
    func reloadPreservingSelection() {
        loadViewIfNeeded()
        guard let model else { return }
        let newOptions = OutlinePreferences.options
        let optionsChanged = newOptions != options
        options = newOptions
        refreshSceneSides()
        let isInsertReload = allowanceAwaitingInsertReload
        allowanceAwaitingInsertReload = false
        openTaskScope = projectedScope(in: model)
        if !isInsertReload {
            // The allowance survives the reload its own insert caused
            // and this one (so a command that reloads twice still shows
            // the node); an unrelated reload expires it (ADR-0047).
            filterAllowance.removeAll()
        }
        let rows = OutlineModel.rows(
            in: model, scope: openTaskScope, sideOf: sideOf)
        displayedRows = rows
        updateEmptyHint()
        var depths: [String: Int] = [:]
        for row in rows {
            depths[row.id] = row.depth
        }
        rowDepths = depths

        let ids = rows.map(\.id)
        // Tag values are passed ALWAYS; the row view decides whether a
        // tag draws as a pill under the title or as the trailing glyph
        // (F-OUT-2's indicators), so hiding the pills never strips the
        // data the glyph needs.
        decorationsByID = OutlineDecorations.decorations(
            in: model, ids: ids, measurer: OutlineRowMetrics.measurer, now: now)
        let idSet = Set(ids)
        heightCache = heightCache.filter { idSet.contains($0.key) }

        let selected = selectedRowIDs()
        let editingID = editingRowID
        let draft = editingDraft
        let caret = editingTextView?.selectedRange()

        let structureStable = rows == previousRows && !optionsChanged && previousOptions != nil
        var changed = IndexSet()
        if structureStable {
            for (index, row) in rows.enumerated()
            where previousContent[row.id] != model.nodes[row.id] {
                changed.insert(index)
            }
        }

        isSyncingViewToModel = true
        if structureStable {
            if !changed.isEmpty {
                outlineView.reloadData(
                    forRowIndexes: changed, columnIndexes: IndexSet(integer: 0))
                outlineView.noteHeightOfRows(withIndexesChanged: changed)
            }
        } else {
            outlineView.reloadData()
            syncExpansion(with: model)
        }
        isSyncingViewToModel = false

        previousRows = rows
        previousOptions = options
        previousContent = {
            var contents: [String: Node] = [:]
            for row in rows {
                contents[row.id] = model.nodes[row.id]
            }
            return contents
        }()

        selectRows(ids: selected.filter { model.nodes[$0] != nil })
        // An open session survives external changes (undo while
        // editing, canvas edits) when its row does; otherwise the draft
        // is dropped — committing into a deleted row is a no-op.
        if let editingID, model.nodes[editingID] != nil {
            embedEditor(rowID: editingID, title: draft ?? model.nodes[editingID]!.title, caret: caret)
        } else {
            teardownEditor()
        }
    }

    func installEmptyHint(in scroll: NSScrollView) {
        emptyHint.alignment = .center
        emptyHint.maximumNumberOfLines = 0
        emptyHint.textColor = .secondaryLabelColor
        emptyHint.isHidden = true
        scroll.addSubview(emptyHint)
    }

    func layoutEmptyHint() {
        guard !emptyHint.isHidden else { return }
        let size = emptyHint.sizeThatFits(NSSize(width: max(view.bounds.width - 40, 0), height: 200))
        emptyHint.frame = NSRect(
            x: ((view.bounds.width - size.width) / 2).rounded(),
            y: ((view.bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    }

    private func updateEmptyHint() {
        emptyHint.isHidden = !displayedRows.isEmpty
        emptyHint.stringValue =
            model?.nodes.isEmpty == false
            ? "No open tasks here."
            : "The outline lists the ideas in a mind map.\nPress ⇧⏎ to add the first one."
        layoutEmptyHint()
    }

    /// Keeps the previous-options comparison in one place.
    private var now: Date { nowProvider?() ?? Date() }

    /// Expands/collapses every item to mirror `node.folded`.
    private func syncExpansion(with model: MapModel) {
        func visit(_ id: String) {
            guard let node = model.nodes[id] else { return }
            let children = displayedChildren(of: id, in: model)
            guard !children.isEmpty else { return }
            let expanded = !node.folded
            if expanded != outlineView.isItemExpanded(id) {
                if expanded {
                    outlineView.expandItem(id)
                } else {
                    outlineView.collapseItem(id)
                }
            }
            guard expanded else { return }
            for child in children {
                visit(child)
            }
        }
        for root in rootIDs(in: model) { visit(root) }
    }

    /// Depth of `id` in the displayed outline (0 = root section), from
    /// the cached projection; the row views' indent guides read it.
    func depth(of id: String) -> Int {
        rowDepths[id] ?? 0
    }

    // MARK: projection (F-OUT-5 filter) + row data

    /// The top-level rows: the model's roots, restricted to the live
    /// open-tasks scope when the filter is on.
    func rootIDs() -> [String] {
        guard let model else { return [] }
        return rootIDs(in: model)
    }

    private func rootIDs(in model: MapModel) -> [String] {
        guard let scope = openTaskScope else { return model.roots }
        return model.roots.filter { scope.contains($0) }
    }

    /// The displayed children of `id`, side-aware and filter-aware.
    func displayedChildren(of id: String) -> [String] {
        guard let model else { return [] }
        return displayedChildren(of: id, in: model)
    }

    private func displayedChildren(of id: String, in model: MapModel) -> [String] {
        OutlineModel.displayedChildren(
            of: id, in: model, scope: openTaskScope, sideOf: sideOf)
    }

    /// True when `id` has at least one displayed child — the
    /// disclosure-triangle predicate (a filtered-out subtree has none).
    func hasDisplayedChildren(_ id: String) -> Bool {
        !displayedChildren(of: id).isEmpty
    }

    /// Re-reads the persisted options and rebuilds (the View ▸ Outline
    /// Options menu calls this on every open document window).
    func reloadOptions() {
        // Toggling the filter ends the "recently inserted" allowance: it
        // exists only so a fresh drop is not swallowed by the current
        // filter (ADR-0047).
        if OutlinePreferences.options.showsOpenTasksOnly != options.showsOpenTasksOnly {
            filterAllowance.removeAll()
            allowanceAwaitingInsertReload = false
        }
        reloadPreservingSelection()
    }

    /// The row's pre-resolved view data: the shared decoration value,
    /// the note preview and a thumbnail lookup. Rebuilt per call, which
    /// is cheap: the decorations are cached per reload, the note
    /// preview is a pure string function and the thumbnail store is a
    /// dictionary hit — so `viewFor` and the height delegate never
    /// rebuild decorations.
    func content(for id: String) -> OutlineRowContent? {
        guard let model, let node = model.nodes[id] else { return nil }
        let decorations = decorationsByID[id]
        let note =
            options.showsNotes
            ? OutlineRowMetrics.notePreview(node.note) : nil
        let thumbnail: CGImage?
        if options.showsImages, let image = node.image {
            thumbnail = thumbnailProvider?(image.asset)
        } else {
            thumbnail = nil
        }
        return OutlineRowContent(
            node: node, decorations: decorations, notePreview: note, thumbnail: thumbnail,
            options: options)
    }

    /// The memoized row height (F-OUT-5/F-OUT-6). The signature — not a
    /// single "current width" — covers every height input, so an
    /// unchanged row hits the cache across reloads no matter how many
    /// depths the visible rows span.
    func height(ofRow id: String) -> CGFloat {
        guard let model, let node = model.nodes[id] else { return Self.rowHeight }
        guard let width = rowContentWidth(depth: rowDepths[id] ?? 0) else {
            // First show: the view has no real width yet, so measuring
            // would bake a guess into the memo. Answer the minimum and
            // re-measure every row once the width arrives (+Layout).
            return Self.rowHeight
        }
        let decorations = decorationsByID[id]
        let signature = HeightSignature(
            title: node.title,
            note: node.note,
            hasImage: decorations?.image != nil,
            taskMark: decorations?.task,
            due: decorations?.due,
            tags: decorations?.tags ?? [],
            options: options,
            width: width)
        if let entry = heightCache[id], entry.signature == signature {
            return entry.height
        }
        let height = OutlineRowMetrics.height(
            node: node, decorations: decorations, options: options, width: width)
        heightCache[id] = HeightEntry(signature: signature, height: height)
        return height
    }

    /// The content width available to a row at `depth`, nil while the
    /// outline has no real width yet (first show). The estimate is
    /// deliberately a few points narrower than the real cell so the
    /// measured height can never be shorter than what the cell draws.
    func rowContentWidth(depth: Int) -> CGFloat? {
        guard let total = measuredContentWidth else { return nil }
        let indent = CGFloat(depth + 1) * Self.indentPerLevel + 16
        return max(140, total - indent - 10)
    }

    /// The open-tasks scope this reload projects, with the filter
    /// allowance (freshly inserted nodes) folded in — F-OUT-5 hides
    /// everything that is not an open task or its ancestor, but a node
    /// the user just dropped or created must stay visible until the
    /// filter is toggled or an unrelated reload happens (ADR-0047).
    private func projectedScope(in model: MapModel) -> Set<String>? {
        guard options.showsOpenTasksOnly else { return nil }
        var scope = OutlineModel.openTaskScope(in: model)
        for id in filterAllowance where model.nodes[id] != nil {
            scope.insert(id)
        }
        return scope
    }

    /// Arms the filter allowance for the nodes `command` inserts. Called
    /// BEFORE the command performs, because the store's change
    /// notification reloads this outline synchronously.
    func allowInsertedNodes(from command: MapCommand) {
        guard options.showsOpenTasksOnly else { return }
        let inserted = OutlineCommands.insertedNodeIDs(in: command)
        guard !inserted.isEmpty else { return }
        filterAllowance.formUnion(inserted)
        allowanceAwaitingInsertReload = true
    }

    /// The checkbox's action: one `setTaskDone` undo step (F-TSK-1).
    func toggleTask(rowID: String) {
        guard let node = model?.nodes[rowID], let task = node.task else { return }
        if isEditing {
            commitEditingSession()
        }
        perform(OutlineAction(command: .setTaskDone(ids: [rowID], done: !task.done), focus: rowID))
    }

    // MARK: type-select (F-OUT-6)

    /// Plain letters jump to the next row whose title starts with the
    /// typed prefix, case/diacritic-insensitively and wrapping. A pause
    /// longer than `typeSelectWindow` starts a fresh prefix. Never runs
    /// while a cell edits (the editor owns the keyboard then).
    func performTypeSelect(with event: NSEvent) -> Bool {
        guard !isEditing, let characters = event.characters, !characters.isEmpty else {
            return false
        }
        let flags = event.modifierFlags
        guard !flags.contains(.command), !flags.contains(.option), !flags.contains(.control)
        else { return false }
        guard
            !characters.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else { return false }

        let timestamp = ProcessInfo.processInfo.systemUptime
        if timestamp - lastTypeSelectTime > Self.typeSelectWindow {
            typeSelectBuffer = ""
        }
        typeSelectBuffer += characters
        lastTypeSelectTime = timestamp

        guard let model else { return false }
        guard
            let target = OutlineModel.typeSelectTarget(
                prefix: typeSelectBuffer, from: primarySelectedRowID(), in: displayedRows,
                title: { model.nodes[$0]?.title.text ?? "" })
        else { return true }
        selectRows(ids: [target])
        return true
    }
}
