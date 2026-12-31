import AppKit
import CoreGraphics
import MapCore
import MapRender

/// One VoiceOver row for a visible scene node (SPEC §11.6).
///
/// Role: `.row` (`AXRow`) — the role `NSOutlineView` rows report. macOS
/// has no distinct "outline row" role, so the closest fitting role is
/// the row and the *outline-ness* is carried by the disclosure
/// attributes this element also implements — `disclosedByRow`,
/// `disclosedRows`/children and `disclosed` — exactly how AppKit's own
/// outline conveys hierarchy (ADR-0007).
///
/// The label is the node's title (an empty node reads "Empty node"); the
/// value describes the subtree ("3 children, collapsed" / "1 child,
/// expanded" / "leaf", then the decoration text: task state and
/// progress, tag names, note/link presence and — F-TSK-3 — the due date
/// and priority). Disclosure and custom actions are set at build time and
/// refreshed when the scene changes; the selection is the canvas's own, read
/// and set through this row; the frame is
/// computed live from the canvas's camera and window so it stays correct
/// through pan and zoom without any invalidation traffic.
///
/// Isolation: `NSAccessibilityElement` is a nonisolated base — its
/// methods satisfy the old protocol's nonisolated requirements — and
/// AppKit invokes all of them on the main thread. This class matches
/// that isolation (it is *not* `@MainActor`), touching `@MainActor`
/// state only inside `MainActor.assumeIsolated`, which is exact here
/// because AppKit never calls accessibility methods off the main
/// thread.
///
/// The element never mutates the model: custom actions forward the node
/// id to the host-set closures on `CanvasAccessibility` (SPEC §11.3 —
/// the host performs the `MapStore` command).
final class CanvasAccessibilityElement: NSAccessibilityElement {
    /// The scene node this row speaks for.
    let nodeID: String

    private weak var canvas: CanvasView?

    init(canvas: CanvasView, nodeID: String) {
        self.canvas = canvas
        self.nodeID = nodeID
        super.init()
        setAccessibilityRole(.row)
        setAccessibilityParent(canvas)
    }

    // MARK: static attributes (set at build time)

    /// Label, value, disclosure and the custom actions for this row. `model` is the source model the scene was built from
    /// (nil falls back to scene-only knowledge: a node without children
    /// in the scene reads as a leaf).
    @MainActor
    func configure(
        node: SceneNode, model: MapModel?, hooks: CanvasAccessibility
    ) {
        let text = node.title.text.trimmingCharacters(in: .whitespacesAndNewlines)
        setAccessibilityLabel(text.isEmpty ? "Empty node" : text)
        setAccessibilityValue(
            Self.valueText(
                nodeID: nodeID, model: model, taskText: hooks.taskProgressText?(nodeID),
                decorations: node.decorations,
                relationText: hooks.relationValueText?(nodeID)))
        let folded = model?.nodes[nodeID]?.folded ?? false
        setAccessibilityDisclosed(!folded)
        setAccessibilityCustomActions(
            Self.actions(for: nodeID, model: model, canvas: canvas, hooks: hooks))
    }

    /// Wires the outline hierarchy: a row's disclosed rows are its
    /// visible children; `disclosedByRow` is the parent row (nil at the
    /// roots — the canvas group is their parent).
    func setHierarchy(children: [CanvasAccessibilityElement], parent: CanvasAccessibilityElement?) {
        setAccessibilityChildren(children)
        setAccessibilityDisclosedRows(children)
        setAccessibilityDisclosedByRow(parent)
    }

    /// The row's subtree description (SPEC §11.6: "3 children,
    /// collapsed" — with M3's decorations appended: task state and
    /// progress, the tag names, note/link presence; the task-progress
    /// hook for hosts that don't model decorations; and with relations,
    /// "…, in boundary <title>" / "summarized").
    static func valueText(
        nodeID: String, model: MapModel?, taskText: String?, decorations: NodeDecorations?,
        relationText: String? = nil
    ) -> String {
        let node = model?.nodes[nodeID]
        let base: String
        switch node?.children.count ?? 0 {
        case 0:
            base = "leaf"
        case 1:
            base = "1 child, \(node?.folded == true ? "collapsed" : "expanded")"
        case let count:
            base = "\(count) children, \(node?.folded == true ? "collapsed" : "expanded")"
        }
        var parts = [base]
        if let decorations {
            parts.append(contentsOf: Self.decorationText(decorations))
        } else if let taskText, !taskText.isEmpty {
            parts.append(taskText)
        }
        if let relationText, !relationText.isEmpty {
            parts.append(relationText)
        }
        return parts.joined(separator: ", ")
    }

    /// The VoiceOver text of a node's decorations: "task, done" /
    /// "task, open" / "task 7 of 12 done", the due date and overdue
    /// state, the priority, the tag names, "has note", "has link"
    /// (SPEC §11.6, minimally extending ADR-0007's row).
    static func decorationText(_ decorations: NodeDecorations) -> [String] {
        var parts: [String] = []
        switch decorations.task {
        case .checkbox(let done):
            parts.append(done ? "task, done" : "task, open")
        case .progress(let completed, let total):
            parts.append("task \(completed) of \(total) done")
        case nil:
            break
        }
        if let due = decorations.due {
            parts.append(due.isOverdue ? "overdue \(due.text)" : "due \(due.text)")
        }
        if let priority = decorations.priority {
            parts.append("priority \(priority)")
        }
        if !decorations.tags.isEmpty {
            parts.append("tags " + decorations.tags.map(\.name).joined(separator: " "))
        }
        if decorations.hasNote {
            parts.append("has note")
        }
        if decorations.linkURL != nil {
            parts.append("has link")
        }
        return parts
    }

    /// The custom actions this row offers (SPEC §11.6): Add Child, Add
    /// Sibling, Fold/Unfold (only nodes with children), Edit, and — for
    /// a node with connections (F-REL-1) — one "Connected to <title>"
    /// jump per peer.
    @MainActor
    private static func actions(
        for nodeID: String, model: MapModel?, canvas: CanvasView?, hooks: CanvasAccessibility
    ) -> [NSAccessibilityCustomAction] {
        var actions: [NSAccessibilityCustomAction] = []
        actions.append(
            NSAccessibilityCustomAction(name: "Add Child") { [weak canvas] in
                MainActor.assumeIsolated {
                    canvas?.accessibility.onAddChild?(nodeID)
                }
                return true
            })
        actions.append(
            NSAccessibilityCustomAction(name: "Add Sibling") { [weak canvas] in
                MainActor.assumeIsolated {
                    canvas?.accessibility.onAddSibling?(nodeID)
                }
                return true
            })
        if model?.nodes[nodeID]?.children.isEmpty == false {
            let foldName = model?.nodes[nodeID]?.folded == true ? "Unfold" : "Fold"
            actions.append(
                NSAccessibilityCustomAction(name: foldName) { [weak canvas] in
                    MainActor.assumeIsolated {
                        canvas?.accessibility.onToggleFold?(nodeID)
                    }
                    return true
                })
        }
        actions.append(
            NSAccessibilityCustomAction(name: "Edit") { [weak canvas] in
                MainActor.assumeIsolated {
                    canvas?.accessibility.onEdit?(nodeID)
                }
                return true
            })
        for peer in hooks.connectionPeers?(nodeID) ?? [] {
            let peerID = peer.id
            actions.append(
                NSAccessibilityCustomAction(name: "Connected to \(peer.title)") { [weak canvas] in
                    MainActor.assumeIsolated {
                        canvas?.accessibility.onSelectConnectionPeer?(peerID)
                    }
                    return true
                })
        }
        return actions
    }

    /// The node's context menu, for whoever has no pointer.
    override func accessibilityPerformShowMenu() -> Bool {
        let (canvas, id) = (canvas, nodeID)
        return MainActor.assumeIsolated {
            guard let canvas, let frame = canvas.scene?.nodes[id]?.frame else { return false }
            canvas.showContextMenu(
                at: canvas.camera.screenPoint(for: CGPoint(x: frame.midX, y: frame.midY)))
            return true
        }
    }

    // MARK: live attributes

    override func isAccessibilitySelected() -> Bool {
        let (canvas, id) = (canvas, nodeID)
        return MainActor.assumeIsolated { canvas?.selection.contains(id) ?? false }
    }

    /// VoiceOver, Voice Control and other assistive apps select a node here.
    override func setAccessibilitySelected(_ selected: Bool) {
        let (canvas, id) = (canvas, nodeID)
        MainActor.assumeIsolated {
            guard let canvas, canvas.selection.contains(id) != selected else { return }
            if selected, canvas.pendingConnectionSource != nil {
                canvas.completeConnectionMode(with: id)
                return
            }
            if selected { canvas.board.select([]) }
            canvas.setSelection(selected ? [id] : canvas.selection.subtracting([id]))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        setAccessibilitySelected(true)
        return canvas != nil
    }

    /// The row's frame in the canvas's view space — the camera math
    /// alone, testable headlessly. `accessibilityFrame()` converts this
    /// to screen coordinates through the window.
    func frameInView() -> NSRect {
        guard let canvas else { return .zero }
        let nodeID = self.nodeID
        return MainActor.assumeIsolated { Self.viewFrame(of: nodeID, in: canvas) }
    }

    /// Screen-space frame, kept correct through camera pan/zoom and
    /// window moves because it is derived on every query.
    override func accessibilityFrame() -> NSRect {
        let canvas = self.canvas
        let nodeID = self.nodeID
        return MainActor.assumeIsolated {
            guard let canvas else { return .zero }
            let windowFrame = canvas.convert(Self.viewFrame(of: nodeID, in: canvas), to: nil)
            return canvas.window?.convertToScreen(windowFrame) ?? windowFrame
        }
    }

    /// The node's scaled frame in view space (`frameInView`'s math).
    @MainActor
    private static func viewFrame(of nodeID: String, in canvas: CanvasView) -> NSRect {
        guard let node = canvas.scene?.nodes[nodeID] else { return .zero }
        let camera = canvas.camera
        let origin = camera.screenPoint(for: node.frame.origin)
        return NSRect(
            origin: origin,
            size: CGSize(
                width: node.frame.width * camera.scale,
                height: node.frame.height * camera.scale))
    }
}
