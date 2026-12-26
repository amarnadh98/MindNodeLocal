import AppKit
import CanvasKit
import MapRender

/// The study session's corner minimap (F-STD-4): a simplified scene —
/// node rects in their branch colors, no text — with the current card's
/// node outlined. Geometry is `MinimapProjection` (the F-CAN-6 minimap's
/// own fit math), so the two views agree on what a minimap is.
@MainActor
final class SessionMinimapView: NSView {
    static let preferredSize = CGSize(width: 180, height: 128)
    private var projection: MinimapProjection?
    private var frames: [String: CGRect] = [:]
    private var highlightID: String?
    private var scene: CanvasScene?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    /// The scene to mirror plus the card node to highlight: keeps the
    /// scene and its node frames, then draws.
    func setScene(_ scene: CanvasScene, highlight: String?) {
        frames = scene.nodes.mapValues(\.frame)
        projection = MinimapProjection.fit(sceneBounds: scene.bounds, in: bounds.size, padding: 8)
        self.scene = scene
        highlightID = highlight
        needsDisplay = true
    }

    /// Moves the highlight to another card's node (no scene rebuild).
    func setHighlight(_ id: String?) {
        highlightID = id
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // A hairline material-ish backdrop keeps the minimap readable on
        // the theme background without a real visual-effect view.
        context.setFillColor(NSColor.controlBackgroundColor.withAlphaComponent(0.85).cgColor)
        context.fill(bounds)
        guard let projection, let scene else { return }
        context.setStrokeColor(NSColor.tertiaryLabelColor.cgColor)
        context.setLineWidth(1)
        for drawing in scene.drawings {
            context.stroke(projection.rect(for: drawing.frame))
        }
        for node in scene.nodes.values {
            context.setFillColor(node.style.fillColor ?? NSColor.controlAccentColor.cgColor)
            context.fill(projection.rect(for: node.frame))
        }
        guard let highlightID, let frame = frames[highlightID] else { return }
        let ring = projection.rect(for: frame).insetBy(dx: -3, dy: -3)
        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.setLineWidth(2)
        context.addPath(CGPath(roundedRect: ring, cornerWidth: 3, cornerHeight: 3, transform: nil))
        context.strokePath()
    }
}
