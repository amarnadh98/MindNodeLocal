import AppKit
import MapCore

/// The words beside the pointer while a node is dragged, wherever the
/// highlighted landing slot does not already say what letting go will do.
/// Over empty canvas a branch goes back to its place (ADR-0032), which
/// looks like nothing happened unless the ways to keep it there are named.
@MainActor
final class DragHintView: NSView {
    private let label = NSTextField(labelWithString: "")

    var text: String? {
        didSet {
            guard text != oldValue else { return }
            isHidden = text == nil
            label.stringValue = text ?? ""
            label.sizeToFit()
            // A little spare: the last glyph is clipped at the exact width.
            label.setFrameSize(NSSize(width: ceil(label.frame.width) + 4, height: ceil(label.frame.height)))
            label.setFrameOrigin(NSPoint(x: 10, y: 5))
            setFrameSize(NSSize(width: label.frame.width + 18, height: label.frame.height + 10))
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.zPosition = 20
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        addSubview(label)
        isHidden = true
        // The drag is a pointer gesture; its keyboard ways are in the menus.
        setAccessibilityElement(false)
        label.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.94).cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Below and right of the pointer, or on its other side at an edge.
    func place(at pointer: CGPoint, in bounds: CGRect) {
        let gap: CGFloat = 18
        var origin = CGPoint(x: pointer.x + gap, y: pointer.y + gap)
        if origin.x + frame.width > bounds.maxX - 8 { origin.x = pointer.x - gap - frame.width }
        if origin.y + frame.height > bounds.maxY - 8 { origin.y = pointer.y - gap - frame.height }
        setFrameOrigin(CGPoint(x: max(origin.x, bounds.minX + 8), y: max(origin.y, bounds.minY + 8)))
    }
}

extension CanvasView {
    var dragHint: DragHintView { overlays.dragHint }

    /// What letting go now does, in words; nil where the canvas shows it.
    static func dragHint(_ session: DragSession, movesRoots: Bool) -> String? {
        let modifiers = session.modifiers
        if modifiers.connectKey || modifiers.shift {
            if case .reparent = session.target { return "Connects the two" }
            return "Drop on a node to connect"
        }
        if modifiers.detachKey { return movesRoots ? nil : "Becomes a map of its own" }
        if modifiers.option { return "Stays where you drop it" }
        guard case .newRoot = session.target, !movesRoots else { return nil }
        return "Goes back · hold ⌥ to place it here, D to detach"
    }

    func showDragHint(_ session: DragSession, movesRoots: Bool) {
        if dragHint.superview == nil { addSubview(dragHint) }
        dragHint.text = Self.dragHint(session, movesRoots: movesRoots)
        if dragHint.text != nil { dragHint.place(at: session.lastViewPoint, in: bounds) }
    }

    func hideDragHint() {
        dragHint.removeFromSuperview()
        dragHint.text = nil
    }
}
