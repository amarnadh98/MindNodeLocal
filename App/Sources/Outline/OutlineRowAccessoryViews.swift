import AppKit
import CanvasKit
import CoreGraphics
import MapCore
import MapRender

/// The row's task mark, due chip and tag pills (F-TSK-1/2/3, F-TAG-1),
/// split out of `OutlineRowCellView` to keep both files under the lint
/// budget. They are small pure-drawing views fed by the shared
/// `NodeDecorations`, and each is exposed to VoiceOver as the value it
/// draws (a checkbox, a progress description or static text).

/// The shared task mark (F-TSK-1/2): a checkbox for a leaf task, a
/// progress ring for a branch. Clicking a checkbox flips the task
/// through the document's store (one `setTaskDone` undo step).
///
/// VoiceOver: a checkbox exposes `.checkBox`; a progress ring is NOT a
/// disabled checkbox — it is a non-actionable `.progressIndicator`
/// whose value reads "3 of 5 tasks completed".
@MainActor
final class OutlineTaskButton: NSButton {
    var mark: TaskMark? {
        didSet {
            isHidden = mark == nil
            if case .checkbox = mark {
                isEnabled = true
            } else {
                isEnabled = false
            }
            applyAccessibility(for: mark)
            needsDisplay = true
        }
    }
    var rowID: String?
    weak var controller: OutlineViewController?

    init() {
        super.init(frame: .zero)
        isBordered = false
        isTransparent = true
        title = ""
        target = self
        action = #selector(toggle)
        focusRingType = .none
        setAccessibilityElement(true)
        applyAccessibility(for: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    /// The mark's accessibility shape: an actionable checkbox, or a
    /// progress description for the ring (never a disabled checkbox).
    private func applyAccessibility(for mark: TaskMark?) {
        switch mark {
        case .checkbox:
            setAccessibilityRole(.checkBox)
            setAccessibilityLabel("Task")
            setAccessibilityValue(accessibilityValueString)
        case .progress:
            setAccessibilityRole(.progressIndicator)
            setAccessibilityLabel("Task progress")
            setAccessibilityValue(accessibilityValueString)
        case nil:
            setAccessibilityRole(.unknown)
            setAccessibilityLabel("Task")
            setAccessibilityValue("")
        }
    }

    private var accessibilityValueString: String {
        switch mark {
        case .checkbox(done: true): "Completed"
        case .checkbox(done: false): "Not completed"
        case .progress(let completed, let total): "\(completed) of \(total) tasks completed"
        case nil: ""
        }
    }

    @objc private func toggle() {
        guard case .checkbox = mark, let rowID else { return }
        controller?.toggleTask(rowID: rowID)
    }

    override func draw(_ dirtyRect: NSRect) {
        switch mark {
        case .checkbox(let done):
            drawCheckbox(done: done)
        case .progress(let completed, let total):
            drawProgressRing(completed: completed, total: total)
        case nil:
            break
        }
    }

    private func drawCheckbox(done: Bool) {
        let box = bounds.insetBy(dx: 1.25, dy: 1.25)
        let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
        path.lineWidth = 1.5
        NSColor.secondaryLabelColor.setStroke()
        path.stroke()
        guard done else { return }
        let check = NSBezierPath()
        check.move(to: NSPoint(x: bounds.minX + bounds.width * 0.22, y: bounds.midY + 1))
        check.line(to: NSPoint(x: bounds.minX + bounds.width * 0.44, y: bounds.maxY - 3))
        check.line(to: NSPoint(x: bounds.maxX - 2, y: bounds.minY + 3))
        check.lineWidth = 1.8
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        NSColor.labelColor.setStroke()
        check.stroke()
    }

    private func drawProgressRing(completed: Int, total: Int) {
        guard total > 0 else { return }
        let inset = bounds.insetBy(dx: 1.75, dy: 1.75)
        let ring = NSBezierPath(ovalIn: inset)
        ring.lineWidth = 1.75
        NSColor.secondaryLabelColor.setStroke()
        ring.stroke()
        guard completed > 0 else { return }
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) / 2 - 2.5
        let wedge = NSBezierPath()
        wedge.move(to: center)
        wedge.appendArc(
            withCenter: center, radius: radius, startAngle: -90,
            endAngle: -90 + CGFloat(completed) / CGFloat(total) * 360, clockwise: false)
        wedge.close()
        NSColor.labelColor.setFill()
        wedge.fill()
    }
}

/// The due-date chip (F-TSK-3): the same label the canvas draws, red
/// when overdue. Pure drawing; the label/width come from the shared
/// decoration value. Exposed to VoiceOver as static text so the label
/// is actually read (a bare `NSView` is not an accessibility element).
@MainActor
final class OutlineDueChip: NSView {
    var badge: DueDateBadge? {
        didSet {
            isHidden = badge == nil
            setAccessibilityValue(badge?.text ?? "")
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Due")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let badge else { return }
        let color = badge.isOverdue ? NSColor.systemRed : NSColor.secondaryLabelColor
        let background =
            badge.isOverdue
            ? NSColor.systemRed.withAlphaComponent(0.16)
            : NSColor.quaternaryLabelColor.withAlphaComponent(0.55)
        let rect = bounds.insetBy(dx: 0, dy: 0.5)
        background.setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NodeDecorationMetrics.dueChipFontSize, weight: .medium),
            .foregroundColor: color,
        ]
        let size = (badge.text as NSString).size(withAttributes: attributes)
        let origin = NSPoint(
            x: max(2, (rect.width - size.width) / 2), y: (rect.height - size.height) / 2)
        (badge.text as NSString).draw(at: origin, withAttributes: attributes)
    }
}

/// The tag pills under a title (F-TAG-1): the tag's color with a
/// contrast-appropriate label, stopping at the row's right edge.
/// Exposed to VoiceOver as static text listing the tag names.
@MainActor
final class OutlineTagPillsView: NSView {
    var pills: [TagPill] = [] {
        didSet {
            isHidden = pills.isEmpty
            setAccessibilityValue(pills.map(\.name).joined(separator: ", "))
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Tags")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let font = NSFont.systemFont(ofSize: 9, weight: .medium)
        var cursor: CGFloat = 0
        for pill in pills {
            let color =
                ThemeHex.color(pill.colorHex).flatMap(NSColor.init(cgColor:))
                ?? NSColor.secondaryLabelColor
            let labelColor: NSColor =
                OutlineTagPillsView.luminance(pill.colorHex) > 0.55
                ? NSColor(calibratedWhite: 0.1, alpha: 1)
                : NSColor.white
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: labelColor,
            ]
            let textWidth = (pill.name as NSString).size(withAttributes: attributes).width
            let width = min(textWidth + 10, bounds.width - cursor)
            guard width > 6 else { break }
            let rect = NSRect(x: cursor, y: 1, width: width, height: bounds.height - 2)
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            let textHeight = (pill.name as NSString).size(withAttributes: attributes).height
            (pill.name as NSString).draw(
                in: rect.insetBy(dx: 5, dy: (rect.height - textHeight) / 2),
                withAttributes: attributes)
            cursor += width + NodeDecorationMetrics.pillGap
            guard cursor < bounds.width else { break }
        }
    }

    /// WCAG-style relative luminance of a `#RRGGBB` color (the same
    /// rule the renderer uses to pick a pill's label color).
    static func luminance(_ hex: String) -> Double {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return 0.5 }
        func channel(_ raw: UInt32) -> Double {
            let component = Double(raw) / 255
            return component <= 0.03928
                ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((value >> 16) & 0xFF)
            + 0.7152 * channel((value >> 8) & 0xFF)
            + 0.0722 * channel(value & 0xFF)
    }
}
