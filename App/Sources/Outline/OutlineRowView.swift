import AppKit
import CanvasKit
import MapCore

/// The outline row view: draws one indent guide per ancestor level at
/// the outline's per-level indent (F-OUT-2), on top of AppKit's own
/// selection drawing.
@MainActor
final class OutlineRowView: NSTableRowView {
    var depth = 0

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard depth > 0 else { return }
        let indent = OutlineViewController.indentPerLevel
        let guide = NSColor.separatorColor.withAlphaComponent(0.55)
        guide.setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        // A guide at each ancestor's nesting column, through the full
        // row height (variable now — notes and tags make rows taller).
        for level in 1...depth {
            let x = (indent * CGFloat(level)).rounded() - 6
            path.move(to: NSPoint(x: x, y: 0))
            path.line(to: NSPoint(x: x, y: bounds.height))
        }
        path.stroke()
    }
}
