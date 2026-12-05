import AppKit
import MapCore

/// Format ▸ Linked From… (F-REL-5): the selected node's backlinks from
/// the library index, in a small popover beside the node. A row click
/// follows the link through the same router cross-map node links use.
/// The list itself is view-only; following a link opens another
/// document and never mutates this one.
@MainActor
extension DocumentWindowController {
    /// Format ▸ Linked From…: one query per invocation, no cached list
    /// (the index changes whenever another map saves).
    @objc func showLinkedFromAction(_ sender: Any?) {
        guard let store = contentStore, let nodeID = canvas.selection.sorted().first else { return }
        let panel = backlinksPanel ?? BacklinksPanelController()
        backlinksPanel = panel
        panel.onOpen = { [weak self] entry in
            self?.openBacklink(entry)
        }
        panel.presentLoading(
            anchor: canvas.viewRect(of: nodeID) ?? canvas.bounds, of: canvas)
        let docID = store.model.docID
        Task { [weak self, panel] in
            let backlinks = await ExternalLinkRouter.shared.backlinks(
                toDocID: docID, nodeID: nodeID)
            guard let self, self.backlinksPanel === panel else { return }
            panel.show(entries: backlinks.map(LinkedFromEntry.init))
        }
    }

    /// Follows a backlink: opens the source map and selects its node.
    func openBacklink(_ entry: LinkedFromEntry) {
        ExternalLinkRouter.shared.open(
            docID: entry.docID, nodeID: entry.nodeID, from: window)
    }
}
