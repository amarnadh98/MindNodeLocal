import AppKit

/// The values the status bar shows (SPEC §4.1: "zoom 100% · 42 nodes ·
/// 3/7 tasks · filter: #exam"). Pure data so the window controller can
/// compute it once per model change and the hosted tests can assert on
/// the exact numbers.
struct StatusBarSnapshot: Equatable {
    var zoomPercent: Int
    var nodeCount: Int
    var tasksDone: Int
    var tasksTotal: Int
    var filterSummary: String?
    /// Hand-drawn shapes, arrows and text (ADR-0049).
    var drawingCount = 0

    /// "42 nodes" / "1 node" (§7.5's UI copy is sentence case).
    var nodesText: String {
        nodeCount == 1 ? "1 node" : "\(nodeCount) nodes"
    }

    /// "3 drawings"; hidden when nothing is drawn.
    var drawingsText: String? {
        drawingCount == 0 ? nil : drawingCount == 1 ? "1 drawing" : "\(drawingCount) drawings"
    }

    /// "3/7 tasks"; hidden when the map has no tasks.
    var tasksText: String? {
        tasksTotal == 0 ? nil : "\(tasksDone)/\(tasksTotal) tasks"
    }

    /// The joined trail after the zoom button.
    var summaryText: String {
        // A pure diagram has no nodes to report.
        [nodeCount == 0 && drawingCount > 0 ? nil : nodesText, drawingsText, tasksText, filterSummary]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static let empty = StatusBarSnapshot(
        zoomPercent: 100, nodeCount: 0, tasksDone: 0, tasksTotal: 0, filterSummary: nil)
}

/// The document window's status bar (SPEC §4.1): a quiet 22 pt glass
/// strip under the canvas showing the live zoom (click to reset), the
/// node count, task progress and the active filter. It never takes
/// part in the map's geometry — it is an overlay, like the minimap —
/// and follows the model/camera callbacks through `update(snapshot:)`
/// and `setZoom(percent:)` so a camera frame never walks the model.
@MainActor
final class StatusBarView: NSVisualEffectView {
    /// The strip's footprint, including its hairline top border.
    static let height: CGFloat = 22

    /// Clicking the zoom %: 100% first, then fit when already at 100%
    /// (the toolbar's pull-down offers the same two destinations).
    var onZoomReset: (() -> Void)?

    private(set) var snapshot = StatusBarSnapshot.empty

    /// The formatted trail (test/accessibility seam).
    var summaryText: String { summaryLabel.stringValue }

    private let zoomButton = NSButton()
    private let summaryLabel = NSTextField(labelWithString: "")
    /// The active leading/trailing/bottom/height constraints, re-made
    /// whenever the strip moves to a different main view.
    private var edgeConstraints: [NSLayoutConstraint] = []

    /// Pins the strip to the visual bottom of `host`. Auto Layout's
    /// bottom anchor is orientation-independent, unlike an autoresizing
    /// mask in a flipped canvas versus an unflipped split/outline view.
    /// The strip is an overlay like the minimap; the find/filter bars
    /// are docked ABOVE its 22 pt, so z-order never lets them collide.
    func attach(to host: NSView) {
        guard superview !== host else { return }
        NSLayoutConstraint.deactivate(edgeConstraints)
        edgeConstraints = []
        removeFromSuperview()
        translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(self)
        edgeConstraints = [
            leadingAnchor.constraint(equalTo: host.leadingAnchor),
            trailingAnchor.constraint(equalTo: host.trailingAnchor),
            bottomAnchor.constraint(equalTo: host.bottomAnchor),
            heightAnchor.constraint(equalToConstant: Self.height),
        ]
        NSLayoutConstraint.activate(edgeConstraints)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("StatusBarView is created directly")
    }

    // MARK: public seams

    /// The full value set (model change / toggle). Counts are computed
    /// by the caller; the bar only formats them.
    func update(_ snapshot: StatusBarSnapshot) {
        self.snapshot = snapshot
        zoomButton.title = "\(snapshot.zoomPercent)%"
        zoomButton.setAccessibilityLabel(
            Self.zoomAccessibilityLabel(percent: snapshot.zoomPercent))
        summaryLabel.stringValue = snapshot.summaryText
        summaryLabel.setAccessibilityLabel(accessibilitySummary(snapshot))
    }

    /// Camera frames only touch the zoom face, and only when the whole
    /// percentage changed — a pan at 100% writes nothing.
    func setZoom(percent: Int) {
        guard snapshot.zoomPercent != percent else { return }
        snapshot.zoomPercent = percent
        zoomButton.title = "\(percent)%"
        zoomButton.setAccessibilityLabel(Self.zoomAccessibilityLabel(percent: percent))
    }

    // MARK: construction

    private func build() {
        material = .underWindowBackground
        blendingMode = .withinWindow
        state = .followsWindowActiveState
        wantsLayer = true

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Status bar")

        configureZoomButton()
        configureSummaryLabel()

        let stack = NSStackView(views: [zoomButton, summaryLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    private func configureZoomButton() {
        zoomButton.title = "100%"
        zoomButton.isBordered = false
        zoomButton.bezelStyle = .inline
        zoomButton.font = .monospacedDigitSystemFont(
            ofSize: NSFont.smallSystemFontSize, weight: .regular)
        zoomButton.contentTintColor = .secondaryLabelColor
        zoomButton.target = self
        zoomButton.action = #selector(zoomPressed)
        zoomButton.toolTip = "Click to reset to 100% (click again to fit)"
        zoomButton.setAccessibilityLabel(Self.zoomAccessibilityLabel(percent: 100))
        zoomButton.setAccessibilityHelp(Self.zoomAccessibilityHelp)
        zoomButton.setContentHuggingPriority(.required, for: .horizontal)
    }

    private func configureSummaryLabel() {
        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.maximumNumberOfLines = 1
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func accessibilitySummary(_ snapshot: StatusBarSnapshot) -> String {
        var parts = [snapshot.nodesText]
        if let tasks = snapshot.tasksText {
            parts.append(tasks)
        }
        if let filter = snapshot.filterSummary {
            parts.append(filter)
        }
        return parts.joined(separator: ", ")
    }

    /// The zoom face does two things, so the label names both: at any
    /// other zoom a click resets to 100%, and at 100% it fits the map
    /// (the same two destinations the toolbar's pull-down offers).
    static func zoomAccessibilityLabel(percent: Int) -> String {
        percent == 100
            ? "Zoom 100 percent, click to fit the map"
            : "Zoom \(percent) percent, click to reset to 100 percent"
    }

    static let zoomAccessibilityHelp =
        "Resets to 100%, then fits the map on the next click."

    // MARK: actions

    @objc private func zoomPressed() {
        onZoomReset?()
    }
}
