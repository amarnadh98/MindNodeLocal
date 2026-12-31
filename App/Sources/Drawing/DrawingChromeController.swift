import AppKit
import CanvasKit
import MapCore
import SwiftUI

/// Hosts the floating drawing palette and style panel over the canvas and
/// keeps them in step with its board.
@MainActor
final class DrawingChromeController {
    let model = DrawingModel()
    private weak var canvas: CanvasView?
    private(set) var palette: NSGlassEffectView?
    private(set) var stylePanel: NSGlassEffectView?
    private var styleHost: NSView?
    private var styleSize = NSSize(width: 196, height: 400)
    private let scroll = NSScrollView()
    /// The panel sits on the left, or on the right when it would cover
    /// what was just selected. It only moves when the selection changes.
    private var isPanelOnRight = false
    private var placedFor: Set<String> = []
    private var paletteHost: NSHostingView<DrawingPalette>?
    /// Each version of the tool strip with its size, widest first.
    private var paletteSizes: [(room: DrawingPalette.Room, size: CGSize)] = []
    private let hint = CanvasHint(labelWithString: "")
    /// Ready-made diagrams, offered on a blank page only.
    private(set) var starters: NSView?
    private var resizeObserver: (any NSObjectProtocol)?

    static let margin: CGFloat = 10

    func attach(to canvas: CanvasView) {
        self.canvas = canvas
        model.board = canvas.board
        canvas.board.onChange = { [weak self] in self?.refresh() }

        let host = NSHostingView(rootView: DrawingPalette(model: model))
        let palette = NSGlassEffectView()
        palette.cornerRadius = 14
        palette.contentView = host
        paletteHost = host
        paletteSizes = DrawingPalette.Room.allCases.map { room in
            (room, NSHostingView(rootView: DrawingPalette(model: model, room: room)).fittingSize)
        }
        palette.setFrameSize(host.fittingSize)
        canvas.addSubview(palette)
        self.palette = palette

        // The rows depend on what is selected: SwiftUI reports each new
        // size, so nothing is measured during a drag.
        let style = NSHostingView(
            rootView: DrawingStylePanel(model: model)
                .fixedSize()
                .onGeometryChange(for: CGSize.self) {
                    $0.size
                } action: { [weak self] size in
                    self?.styleSize = size
                    self?.layout()
                })
        style.sizingOptions = []
        styleHost = style
        scroll.contentView = TopAnchoredClipView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = style
        let panel = NSGlassEffectView()
        panel.cornerRadius = 14
        panel.contentView = scroll
        panel.isHidden = true
        stylePanel = panel

        hint.stringValue =
            "Press R for a box, O for a circle, A for an arrow, T for text\nor pick a tool above. ⇧⏎ starts a mind map."
        hint.alignment = .center
        hint.maximumNumberOfLines = 2
        hint.textColor = .tertiaryLabelColor
        hint.font = .systemFont(ofSize: 14)
        hint.isHidden = true
        canvas.addSubview(hint)
        let starters = NSHostingView(rootView: StarterRow(model: model))
        starters.setFrameSize(starters.fittingSize)
        starters.isHidden = true
        self.starters = starters

        canvas.postsFrameChangedNotifications = true
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: canvas, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
        refresh()
    }

    /// Zen and presenting hide the tools for a while.
    var isSuppressed = false { didSet { refresh() } }

    func refresh() {
        guard let canvas else { return }
        model.refresh()
        let isOn = DocumentPreferences.drawingToolsVisible && !isSuppressed && canvas.board.isEditable()
        show(palette, isOn)
        canvas.topStrip = isOn ? Self.margin + (palette?.frame.height ?? 0) : 0
        let showsStyle = model.showsStyle && !isSuppressed
        if stylePanel?.isHidden == showsStyle {
            show(stylePanel, showsStyle)
            if showsStyle {
                fadeIn(stylePanel)
            }
        }
        let scene = canvas.scene
        hint.isHidden =
            !isOn || scene == nil || scene?.nodes.isEmpty == false || scene?.drawings.isEmpty == false
            || canvas.board.isEditingText
        show(starters, !hint.isHidden)
        chooseSide()
        layout()
    }

    /// Hidden tools leave the canvas: VoiceOver and Voice Control still find
    /// and press SwiftUI buttons inside a view that is only hidden.
    private func show(_ view: NSView?, _ isShown: Bool) {
        guard let view, let canvas else { return }
        view.isHidden = !isShown
        if !isShown {
            view.removeFromSuperview()
        } else if view.superview == nil {
            // Under the hint, so under the minimap and the bars too.
            canvas.addSubview(view, positioned: .below, relativeTo: hint)
        }
    }

    private func chooseSide() {
        guard let canvas, let palette, canvas.board.selection != placedFor else { return }
        guard !canvas.board.selection.isEmpty else {
            placedFor = []
            return
        }
        guard let selected = canvas.board.settledSelectionRect else { return }
        placedFor = canvas.board.selection
        let camera = canvas.camera
        let others = (canvas.scene?.nodes.values.map(\.frame) ?? []) + (canvas.scene?.drawings.map(\.frame) ?? [])
        // The panel's new height is only known a moment later, so compare
        // with the whole column it may fill.
        func column(onRight: Bool) -> CGRect {
            var column = panelFrame(under: palette, in: canvas, onRight: onRight)
            column.size.height = canvas.bounds.maxY - column.minY
            return column
        }
        isPanelOnRight = Self.belongsOnRight(
            now: isPanelOnRight, left: column(onRight: false), right: column(onRight: true), selected: selected,
            others: others.map { frame in
                CGRect(
                    origin: camera.screenPoint(for: frame.origin),
                    size: CGSize(width: frame.width * camera.scale, height: frame.height * camera.scale))
            })
    }

    /// The side that leaves the selection free, then the one that covers
    /// clearly less of the page; else the panel stays where it is.
    static func belongsOnRight(
        now: Bool, left: CGRect, right: CGRect, selected: CGRect, others: [CGRect]
    ) -> Bool {
        func covered(_ column: CGRect, _ rects: [CGRect]) -> CGFloat {
            rects.reduce(0) { sum, rect in
                let shared = column.intersection(rect)
                return shared.isNull ? sum : sum + shared.width * shared.height
            }
        }
        let (here, there) = now ? (right, left) : (left, right)
        let (hidesHere, hidesThere) = (here.intersects(selected), there.intersects(selected))
        if hidesHere != hidesThere { return hidesHere ? !now : now }
        return covered(there, others) < covered(here, others) / 2 ? !now : now
    }

    private func panelFrame(under palette: NSView, in canvas: NSView, onRight: Bool) -> NSRect {
        let top = palette.frame.maxY + Self.margin
        var bottom = canvas.bounds.height - 44 - barsHeight
        if onRight, let minimap = canvas.subviews.first(where: { $0 is MinimapView && !$0.isHidden }) {
            bottom = min(bottom, minimap.frame.minY - Self.margin)
        }
        let height = min(styleSize.height, max(bottom - top, 80))
        // A scroll bar that is always shown takes its own strip.
        let bar =
            height < styleSize.height && scroll.scrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let width = styleSize.width + bar
        let x = onRight ? canvas.bounds.width - width - Self.margin : Self.margin
        return NSRect(x: x, y: top, width: width, height: height)
    }

    /// Bars open along the bottom of the canvas; the style panel ends
    /// above them.
    var barsHeight: CGFloat = 0 { didSet { if barsHeight != oldValue { layout() } } }

    /// The minimap comes and goes with the zoom; only a panel on its side
    /// cares.
    func minimapDidChange() {
        if isPanelOnRight, stylePanel?.isHidden == false { layout() }
    }

    func layout() {
        guard let canvas, let palette else { return }
        if let paletteHost,
            let fit = paletteSizes.first(where: { $0.size.width <= canvas.bounds.width - 16 }) ?? paletteSizes.last,
            paletteHost.rootView.room != fit.room
        {
            paletteHost.rootView = DrawingPalette(model: model, room: fit.room)
            palette.setFrameSize(fit.size)
        }
        // Clear of a read-only banner or a find bar sharing the top edge.
        palette.setFrameOrigin(
            NSPoint(x: max((canvas.bounds.width - palette.frame.width) / 2, 8).rounded(), y: Self.margin))
        if let stylePanel, let styleHost, !stylePanel.isHidden {
            styleHost.setFrameSize(styleSize)
            stylePanel.frame = panelFrame(under: palette, in: canvas, onRight: isPanelOnRight)
        }
        hint.sizeToFit()
        hint.setFrameOrigin(
            NSPoint(
                x: ((canvas.bounds.width - hint.frame.width) / 2).rounded(),
                y: ((canvas.bounds.height - hint.frame.height) / 2).rounded()))
        if let starters {
            starters.setFrameOrigin(
                NSPoint(
                    x: ((canvas.bounds.width - starters.frame.width) / 2).rounded(),
                    y: hint.frame.maxY + 18))
        }
    }

    private func fadeIn(_ view: NSView?) {
        guard let view, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        view.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            view.animator().alphaValue = 1
        }
    }
}

/// "Start from" buttons under the blank page's hint.
private struct StarterRow: View {
    let model: DrawingModel

    var body: some View {
        HStack(spacing: 8) {
            ForEach(DiagramStarter.all) { starter in
                Button(starter.title) { model.insertStarter?(starter) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .help("Start from a \(starter.title.lowercased()) diagram")
            }
        }
        .padding(4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Start from a diagram")
    }
}

/// Content shorter or taller than the panel starts at its top.
private final class TopAnchoredClipView: NSClipView {
    override var isFlipped: Bool { true }
}

/// Placeholder text that never swallows a click meant for the canvas.
private final class CanvasHint: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
