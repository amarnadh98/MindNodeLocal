import AppKit
import CanvasKit
import MapCore
import MapIO

/// The outline's drag & drop half (F-OUT-4, SPEC §6.2): row reorder and
/// re-parenting inside the view, plus the external text/Markdown/OPML/
/// URL flavours the canvas also accepts. Split out of
/// `OutlineDataSource` to keep its body under the lint budget.
extension OutlineDataSource {
    // MARK: drag & drop (F-OUT-4)

    func outlineView(
        _ outlineView: NSOutlineView, pasteboardWriterForItem item: Any
    ) -> NSPasteboardWriting? {
        guard let id = item as? String else { return nil }
        let writer = NSPasteboardItem()
        writer.setString(id, forType: Self.rowType)
        return writer
    }

    /// The drop is validated against the pure builder
    /// (`OutlineCommands.dropCommand`): on the row = becomes its last
    /// child (depth + 1, the horizontal offset meaning of F-OUT-4);
    /// on a gap between rows = the sibling directly below the row
    /// above the gap (vertical reorder / new depth via the gap's
    /// level). The gap above a group's first child reads as on-item.
    func outlineView(
        _ outlineView: NSOutlineView,
        validateDrop info: NSDraggingInfo,
        proposedItem item: Any?,
        proposedChildIndex index: Int
    ) -> NSDragOperation {
        guard let controller else { return [] }
        if let dragged = draggedID(from: info) {
            return validateInternalDrop(
                dragged: dragged, item: item, index: index, controller: controller)
        }
        guard hasExternalPayload(from: info.draggingPasteboard),
            externalInsertion(item: item, index: index) != nil
        else { return [] }
        return .copy
    }

    private func validateInternalDrop(
        dragged: String, item: Any?, index: Int, controller: OutlineViewController
    ) -> NSDragOperation {
        if index == NSOutlineViewDropOnItemIndex {
            guard let target = item as? String else { return [] }
            return dropIsPossible(dragged: dragged, target: target) ? .move : []
        }
        // A gap: the row above it owns the "sibling below" landing.
        if let parentID = item as? String {
            guard let parent = model?.nodes[parentID], !parent.folded, index > 0 else { return [] }
            let children = controller.displayedChildren(of: parentID)
            guard children.indices.contains(index - 1) else { return [] }
            return dropIsPossible(dragged: dragged, target: children[index - 1]) ? .move : []
        }
        // A gap among the root sections.
        let roots = controller.rootIDs()
        guard index > 0, roots.indices.contains(index - 1) else { return [] }
        return dropIsPossible(dragged: dragged, target: roots[index - 1]) ? .move : []
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        acceptDrop info: NSDraggingInfo,
        item: Any?,
        childIndex index: Int
    ) -> Bool {
        guard let controller else { return false }
        if let dragged = draggedID(from: info) {
            return acceptInternalDrop(
                dragged: dragged, item: item, index: index, controller: controller)
        }
        let pasteboard = info.draggingPasteboard
        let files = CanvasDropClassifier.fileURLs(from: pasteboard)
        let tooManyTextFiles =
            !files.isEmpty
            && files.allSatisfy { CanvasDropClassifier.textFormat(for: $0) != nil }
            && CanvasDropClassifier.exceedsTextLimit(fileURLs: files)
        if tooManyTextFiles {
            NSSound.beep()
            return false
        }
        guard let payload = externalPayload(from: pasteboard),
            let insertion = externalInsertion(item: item, index: index),
            let action = externalDropAction(
                payload, parent: insertion.parent, index: insertion.index,
                unfold: insertion.unfold)
        else { return false }
        if case .text(let text, _) = payload, CanvasDropClassifier.exceedsTextLimit(text) {
            NSSound.beep()
            return false
        }
        controller.perform(action)
        return true
    }

    private func acceptInternalDrop(
        dragged: String, item: Any?, index: Int, controller: OutlineViewController
    ) -> Bool {
        guard let model else { return false }
        let asChild: Bool
        let target: String?
        if index == NSOutlineViewDropOnItemIndex {
            asChild = true
            target = item as? String
        } else if let parentID = item as? String {
            asChild = false
            let children = controller.displayedChildren(of: parentID)
            guard children.indices.contains(index - 1) else { return false }
            target = children[index - 1]
        } else {
            asChild = false
            let roots = controller.rootIDs()
            guard roots.indices.contains(index - 1) else { return false }
            target = roots[index - 1]
        }
        guard let target,
            dropIsPossible(dragged: dragged, target: target),
            let action = OutlineCommands.dropCommand(
                dragged: dragged, target: target, asChild: asChild, in: model,
                sideOf: controller.sideOf)
        else { return false }
        controller.perform(action)
        return true
    }

    private func draggedID(from info: NSDraggingInfo) -> String? {
        let pasteboard = info.draggingPasteboard
        guard let item = pasteboard.pasteboardItems?.first else { return nil }
        return item.string(forType: Self.rowType)
    }

    /// The dragged row can land on `target` unless the target is the
    /// row itself or inside its own subtree (F-OUT-4).
    private func dropIsPossible(dragged: String, target: String) -> Bool {
        guard let model else { return false }
        return dragged != target
            && !OutlineModel.descendantIDs(of: [dragged], in: model).contains(target)
    }

    // MARK: external drops (SPEC §6.2, F-OUT-4)

    /// What an external drag carries, resolved from the pasteboard.
    enum ExternalDropPayload: Equatable {
        case text(String, PasteFormat?)
        case url(String, String?)
    }

    /// Where an external drop lands: a small value instead of a
    /// three-member tuple (the lint budget's tuple rule).
    struct ExternalInsertion {
        let parent: String?
        let index: Int
        let unfold: String?
    }

    /// Cheap validation: does the pasteboard declare an outline flavour?
    /// Only the declared types are inspected (ADR-0042); the payload —
    /// file names, then file contents — is materialised once, on accept.
    /// A non-text file therefore passes here and is rejected when the
    /// drop is accepted.
    func hasExternalPayload(from pasteboard: NSPasteboard) -> Bool {
        CanvasDropClassifier.declares(CanvasDropClassifier.outlineDropTypes, on: pasteboard)
    }

    /// Reads the same external flavours the canvas accepts. Text files
    /// (`.md`, `.opml`, `.txt`) are parsed from disk; a file drop of
    /// any other kind is not outline content, so it stays rejected.
    func externalPayload(from pasteboard: NSPasteboard) -> ExternalDropPayload? {
        let files = CanvasDropClassifier.fileURLs(from: pasteboard)
        if !files.isEmpty {
            guard let text = CanvasDropClassifier.text(fromFileURLs: files) else { return nil }
            return .text(text.text, pasteFormat(text.format))
        }
        if let url = CanvasDropClassifier.url(from: pasteboard) {
            return .url(url.url, url.title)
        }
        guard let text = CanvasDropClassifier.text(from: pasteboard) else { return nil }
        return .text(text.text, pasteFormat(text.format))
    }

    /// Where an external drop lands: on a row = that row's last child
    /// (unfolding it in the same step when needed); in a gap = the
    /// sibling directly below the row above the gap, following the same
    /// side-aware rule as an internal row drag.
    func externalInsertion(item: Any?, index: Int) -> ExternalInsertion? {
        guard let model, let controller else { return nil }
        if index == NSOutlineViewDropOnItemIndex {
            guard let target = item as? String, let node = model.nodes[target] else { return nil }
            return ExternalInsertion(
                parent: target, index: node.children.count, unfold: node.folded ? target : nil)
        }
        if let parentID = item as? String {
            guard let parent = model.nodes[parentID], !parent.folded else { return nil }
            if index <= 0 {
                return ExternalInsertion(parent: parentID, index: 0, unfold: nil)
            }
            let children = controller.displayedChildren(of: parentID)
            guard children.indices.contains(index - 1),
                let row = OutlineCommands.insertIndex(
                    below: children[index - 1], in: model, sideOf: controller.sideOf)
            else { return nil }
            return ExternalInsertion(parent: row.parent, index: row.index, unfold: nil)
        }
        if index <= 0 { return ExternalInsertion(parent: nil, index: 0, unfold: nil) }
        let roots = controller.rootIDs()
        guard roots.indices.contains(index - 1),
            let row = OutlineCommands.insertIndex(
                below: roots[index - 1], in: model, sideOf: controller.sideOf)
        else { return nil }
        return ExternalInsertion(parent: row.parent, index: row.index, unfold: nil)
    }

    /// Builds the one command an external drop performs. Internal so
    /// the hosted drop tests can exercise the same path without a live
    /// drag session.
    func externalDropAction(
        _ payload: ExternalDropPayload, parent: String?, index: Int, unfold: String?
    ) -> OutlineAction? {
        guard let model else { return nil }
        let command: MapCommand?
        switch payload {
        case .text(let text, let format):
            command = try? PasteboardParser.pasteCommand(
                fromText: text, parent: parent, index: index, format: format, in: model)
        case .url(let url, let title):
            command = try? PasteboardParser.urlCommand(
                url: url, title: title, parent: parent, index: index, in: model)
        }
        guard let command else { return nil }
        let focus: String
        if case .insertSubtrees(_, let anchors) = command, let first = anchors.first {
            focus = first.id
        } else if let parent {
            focus = parent
        } else {
            return nil
        }
        var commands = [command]
        if let unfold {
            commands.append(.setFolded(id: unfold, folded: false))
        }
        let final = commands.count == 1 ? command : .group(name: "Drop", commands: commands)
        return OutlineAction(command: final, focus: focus)
    }

    private func pasteFormat(_ format: CanvasDropTextFormat) -> PasteFormat? {
        switch format {
        case .auto: return nil
        case .markdown: return .markdown
        case .opml: return .opml
        }
    }
}
