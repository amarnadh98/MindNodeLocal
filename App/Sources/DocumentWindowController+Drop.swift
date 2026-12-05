import AppKit
import CanvasKit
import MapCore
import MapIO
import MapRender

/// External drops on the canvas (SPEC §6.2, F-OUT-4): text, Markdown,
/// OPML and URLs become real map content through the same
/// `PasteboardParser` the clipboard uses, so a drop is ONE
/// `insertSubtrees` undo step. Files and images keep their M3 path
/// (`MediaCoordinator`). The canvas only routes; every model change
/// happens here, through the document's `MapStore` (SPEC §11.3).
@MainActor
extension DocumentWindowController {
    /// Wires the canvas's text/URL drop closures. Called once from
    /// `init`, beside the media drop wiring.
    func installExternalDrop() {
        canvas.onDropText = { [weak self] text, format, nodeID, point in
            self?.performTextDrop(text, format: format, onto: nodeID, at: point)
        }
        canvas.onDropURL = { [weak self] url, title, nodeID, point in
            self?.performURLDrop(url, title: title, onto: nodeID, at: point)
        }
    }

    /// A text/Markdown/OPML drop: the parsed hierarchy becomes the
    /// target node's last children, or new roots (offset to the drop
    /// point) on empty canvas. One undo step.
    func performTextDrop(
        _ text: String, format: CanvasDropTextFormat, onto nodeID: String?, at modelPoint: CGPoint
    ) {
        guard !canvas.isEditing, let store else { return }
        let anchor = dropAnchor(onto: nodeID, in: store.model)
        guard
            let command = try? PasteboardParser.pasteCommand(
                fromText: text, parent: anchor.parent, index: anchor.index,
                format: pasteFormat(format), in: store.model)
        else { return }
        performDropInsertion(
            command, parent: anchor.parent, unfold: anchor.unfold,
            at: modelPoint, in: store.model)
    }

    /// A URL drop: one node titled from the page title (or the URL
    /// itself) carrying the link — under the target, or a floating root
    /// at the drop point. One undo step.
    func performURLDrop(
        _ url: String, title: String?, onto nodeID: String?, at modelPoint: CGPoint
    ) {
        guard !canvas.isEditing, let store else { return }
        let anchor = dropAnchor(onto: nodeID, in: store.model)
        guard
            let command = try? PasteboardParser.urlCommand(
                url: url, title: title, parent: anchor.parent, index: anchor.index,
                in: store.model)
        else { return }
        performDropInsertion(
            command, parent: anchor.parent, unfold: anchor.unfold,
            at: modelPoint, in: store.model)
    }

    /// The drop's landing slot: a node under the cursor parents the
    /// content as its last child — unfolding a folded target in the same
    /// step so the drop is visible, like the outline (ADR-0042) — and
    /// empty canvas appends a root.
    func dropAnchor(
        onto nodeID: String?, in model: MapModel
    ) -> (parent: String?, index: Int, unfold: String?) {
        guard let nodeID, let node = model.nodes[nodeID] else {
            return (nil, model.roots.count, nil)
        }
        return (nodeID, node.children.count, node.folded ? nodeID : nil)
    }

    private func pasteFormat(_ format: CanvasDropTextFormat) -> PasteFormat? {
        switch format {
        case .auto: return nil
        case .markdown: return .markdown
        case .opml: return .opml
        }
    }

    /// Performs the inserted subtrees as one undo step. A folded target
    /// unfolds in the same grouped command, so the drop is visible and
    /// the selection scrolls to it (matching the outline). A root drop
    /// on empty canvas carries the same floating offset the double-click
    /// path uses (F-CAN-5) so the new branch appears where it was
    /// dropped instead of at its auto slot.
    private func performDropInsertion(
        _ command: MapCommand, parent: String?, unfold: String?, at modelPoint: CGPoint,
        in model: MapModel
    ) {
        guard case .insertSubtrees(_, let anchors) = command else {
            perform(command) { _ in [] }
            return
        }
        let ids = Set(anchors.map(\.id))
        var commands: [MapCommand] = [command]
        if let unfold {
            commands.append(.setFolded(id: unfold, folded: false))
        }
        if parent == nil, let first = anchors.first {
            var probe = model
            try? command.apply(to: &probe)
            let scene = SceneGeometry.build(
                model: probe, variant: currentVariant(), measurer: SceneRenderer.sharedMeasurer,
                theme: ThemeCatalog.shared.theme(for: probe))
            let frame = scene.nodes[first.id]?.frame ?? .zero
            commands.append(
                .setOffset(
                    id: first.id,
                    offset: ModelOffset(
                        x: modelPoint.x - frame.midX, y: modelPoint.y - frame.midY)))
        }
        let final = commands.count == 1 ? command : .group(name: "Drop", commands: commands)
        perform(final) { _ in ids }
        canvas.scrollSelectionIntoView()
    }
}
