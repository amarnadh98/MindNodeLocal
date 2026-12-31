import AppKit
import MapCore
import MapRender
import SwiftUI

/// The contextual floating bar (SPEC §6.3): a compact glass bar that
/// appears 12 pt above a settled selection — shape, fill color, text
/// weight/italic, add child, task, note, link and "more" (opens the
/// inspector's Style tab). Every mutation is ONE `MapStore` command
/// over the whole selection (F-EDT-12); view-only state — showing or
/// hiding never touches the model or the undo stack.
///
/// The bar hides while typing or dragging, follows the camera, and
/// lands below the selection when there is no room above.
@MainActor
final class ContextualBarController {
    /// §6.3: the selection must settle for this long before the bar
    /// appears.
    static let settleDelay: Duration = .milliseconds(140)
    /// While typing, the bar waits for a real pause so it never flickers
    /// between quickly added nodes.
    static let typingDelay: Duration = .milliseconds(650)
    /// §6.3: 12 pt above the selection.
    static let verticalGap: CGFloat = 12

    private(set) var bar: NSGlassEffectView?
    /// The bar's row of controls (kept: the bar is built once per window).
    private(set) var controls: NSStackView?
    /// The controls that only make sense outside an editing session.
    private var selectionOnly: [NSView] = []
    private var showTask: Task<Void, Never>?
    weak var host: DocumentWindowController?

    /// The bar's persisted preference (SPEC §6.3: "can be disabled").
    static var isEnabled: Bool {
        (UserDefaults.standard.object(forKey: DocumentPreferences.contextualBarKey)
            as? Bool) ?? true
    }

    // MARK: lifecycle

    func attach(to host: DocumentWindowController) {
        self.host = host
    }

    /// Selection settled: schedule the bar (§6.3's 300 ms), hiding any
    /// live one first so a moving selection never drags the bar along.
    func selectionDidChange() {
        guard let host else { return }
        dismiss()
        guard Self.isEnabled, host.window?.isVisible == true else { return }
        let delay = host.canvas.isEditing ? Self.typingDelay : Self.settleDelay
        showTask = Task { [weak self, weak host] in
            try? await Task.sleep(for: delay)
            // A new node is selected first and opened for typing right
            // after: give the typing its longer pause.
            if delay == Self.settleDelay, host?.canvas.isEditing == true {
                try? await Task.sleep(for: Self.typingDelay)
            }
            guard !Task.isCancelled else { return }
            self?.presentIfNeeded()
        }
    }

    /// Any store change or camera move repositions (or drops) the bar.
    func reposition() {
        // Only a bar already on screen moves now; a hidden one waits for
        // its own settle, so it can't pop in mid-gesture.
        guard isShown else { return }
        presentIfNeeded()
    }

    private var isShown: Bool { bar?.superview != nil }

    /// The typing/dragging contract (§6.3): the bar never rides an
    /// editing session or a drag.
    func dismiss() {
        showTask?.cancel()
        bar?.removeFromSuperview()
    }

    // MARK: presentation

    /// Builds and places the bar when the current state allows it;
    /// returns true when the bar is on screen afterwards.
    @discardableResult
    private func presentIfNeeded() -> Bool {
        guard let host, host.canvas.window != nil,
            !host.canvas.isDragging, !host.canvas.selection.isEmpty, Self.isEnabled
        else {
            dismiss()
            return false
        }
        let canvas = host.canvas
        guard let scene = canvas.scene else { return false }
        // The selection's combined frame, in view coordinates (the same
        // camera math the layer tree pins node layers with).
        var combined: CGRect = .null
        for id in canvas.selection {
            if let frame = scene.nodes[id]?.frame {
                combined = combined.union(frame)
            }
        }
        guard !combined.isNull else { return false }
        let scale = canvas.camera.scale
        let viewRect = CGRect(
            origin: canvas.camera.screenPoint(for: combined.origin),
            size: CGSize(width: combined.width * scale, height: combined.height * scale))

        let bar = self.bar ?? makeBar()
        self.bar = bar
        for view in selectionOnly { view.isHidden = canvas.isEditing }
        let appearing = bar.superview == nil
        if appearing {
            canvas.addSubview(bar)
        }
        controls?.layoutSubtreeIfNeeded()
        let size = controls?.fittingSize ?? bar.fittingSize
        bar.setFrameSize(size)
        let x = min(
            max(viewRect.midX - size.width / 2, 8),
            max(canvas.bounds.width - size.width - 8, 8))
        var others = scene.nodes.values.filter { !canvas.selection.contains($0.id) }.map { node in
            CGRect(
                origin: canvas.camera.screenPoint(for: node.frame.origin),
                size: CGSize(width: node.frame.width * scale, height: node.frame.height * scale))
        }
        if let tools = host.drawingChrome.palette, !tools.isHidden { others.append(tools.frame) }
        let y = Self.top(size: size, x: x, selection: viewRect, others: others, in: canvas.bounds)
        bar.setFrameOrigin(NSPoint(x: x, y: y))
        syncShapeSegment()
        if appearing { fadeIn(bar) }
        return true
    }

    // MARK: construction

    /// Above the selection, or below it when that covers less of the map
    /// (the view is flipped).
    static func top(
        size: CGSize, x: CGFloat, selection: CGRect, others: [CGRect], in bounds: CGRect
    ) -> CGFloat {
        let above = selection.minY - verticalGap - size.height
        let below = selection.maxY + verticalGap
        guard above >= bounds.minY else { return below }
        guard below + size.height <= bounds.maxY else { return above }
        func covered(_ y: CGFloat) -> CGFloat {
            let bar = CGRect(origin: CGPoint(x: x, y: y), size: size)
            return others.reduce(0) { sum, other in
                let shared = bar.intersection(other)
                return shared.isNull ? sum : sum + shared.width * shared.height
            }
        }
        return covered(below) < covered(above) ? below : above
    }

    private func makeBar() -> NSGlassEffectView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        stack.setViews(buildControls(), in: .leading)
        controls = stack
        let bar = NSGlassEffectView()
        bar.cornerRadius = 14
        bar.contentView = stack
        return bar
    }

    /// A short fade: the bar arrives, it doesn't pop.
    private func fadeIn(_ bar: NSView) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            bar.alphaValue = 1
            return
        }
        bar.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            bar.animator().alphaValue = 1
        }
    }

    /// §6.3's node-selection controls. The leading Box|Line segmented
    /// control (ADR-0037) is the discoverable shape choice; fill is a
    /// palette popup; B/I are the text style toggles; the rest route
    /// to the existing first-responder actions. The full eleven-shape
    /// list stays in the inspector's Style tab and Format ▸ Style.
    private func buildControls() -> [NSView] {
        guard host != nil else { return [] }
        let shape = shapeSegment()
        var views: [NSView] = [shape, fillPopup()]
        views.append(button("bold", "Bold text", #selector(boldAction)))
        views.append(button("italic", "Italic text", #selector(italicAction)))
        views.append(NSStackView.separator())
        views.append(button("plus", "Add a child node", #selector(addChildAction)))
        views.append(button("checkmark.circle", "Toggle task", #selector(taskAction)))
        views.append(button("note.text", "Edit the note", #selector(noteAction)))
        views.append(button("link", "Add a link", #selector(linkAction)))
        views.append(NSStackView.separator())
        let more = button("ellipsis.circle", "More style options", #selector(moreAction))
        views.append(more)
        selectionOnly = views.filter { $0 !== shape }
        return views
    }

    private func fillPopup() -> NSView {
        let button = NSButton()
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.refusesFirstResponder = true
        button.controlSize = .small
        button.title = ""
        button.image = NSImage(
            systemSymbolName: "paintpalette", accessibilityDescription: "Fill color")
        button.imagePosition = .imageOnly
        button.action = #selector(fillChosen(_:))
        button.target = self
        button.toolTip = "Fill color"
        button.setAccessibilityLabel("Fill color")
        return button
    }

    private func button(_ symbol: String, _ tooltip: String, _ action: Selector) -> NSView {
        let button = NSButton()
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.refusesFirstResponder = true
        button.controlSize = .small
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        button.imagePosition = .imageOnly
        button.action = action
        button.target = self
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        return button
    }

    // MARK: actions (through the host — one MapStore command each)

    /// The fill palette menu: the theme's branch palette, "None", the
    /// recent colors and the system panel route through the inspector
    /// closure in F-STY-7's order.
    @objc private func fillChosen(_ sender: NSButton) {
        guard let host, let store = host.store else { return }
        let palette =
            store.model.theme?.overrides?.paletteColors
            ?? BuiltInThemes.theme(id: store.model.theme?.id ?? BuiltInThemes.defaultID).light.palette
        let menu = NSMenu(title: "Fill")
        for (index, hex) in palette.enumerated() {
            let entry = NSMenuItem(title: "Color \(index + 1)", action: nil, keyEquivalent: "")
            entry.image = swatchImage(hex)
            entry.action = #selector(fillPicked(_:))
            entry.target = self
            entry.representedObject = hex
            menu.addItem(entry)
        }
        let none = NSMenuItem(title: "No Fill", action: nil, keyEquivalent: "")
        none.action = #selector(fillPicked(_:))
        none.target = self
        none.representedObject = "none"
        menu.addItem(none)
        menu.popUp(
            positioning: nil,
            at: NSPoint(
                x: sender.frame.minX,
                y: sender.frame.maxY + Self.verticalGap / 2),
            in: sender)
    }

    @objc private func fillPicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        host?.performStyleCommandOnSelection {
            .setStyle(ids: $0, patch: NodeStylePatch(fill: raw))
        }
        if raw != "none" {
            DocumentPreferences.noteColorPick(raw)
        }
    }

    /// §6.3's B: a bold text weight toggle (0.4 on, theme weight off).
    @objc private func boldAction() {
        host?.performStyleCommandOnSelection { ids in
            let current =
                (host?.store?.model.nodes[ids.first ?? ""]?.style?.fontWeight ?? nil) == 0.4
            return .setStyle(
                ids: ids, patch: NodeStylePatch(fontWeight: current ? 0.0 : 0.4))
        }
    }

    /// §6.3's I: an italic toggle.
    @objc private func italicAction() {
        host?.performStyleCommandOnSelection { ids in
            let current =
                (host?.store?.model.nodes[ids.first ?? ""]?.style?.fontItalic ?? nil) == true
            return .setStyle(ids: ids, patch: NodeStylePatch(fontItalic: !current))
        }
    }

    /// The existing first-responder actions (their validation and undo
    /// semantics are the menu's).
    @objc private func addChildAction() {
        host?.addChildAction(nil)
    }

    @objc private func taskAction() {
        host?.toggleTaskAction(nil)
    }

    @objc private func noteAction() {
        host?.noteAction(nil)
    }

    @objc private func linkAction() {
        host?.linkAction(nil)
    }

    /// "⋯": the inspector's Style tab (showing the pane if hidden).
    @objc private func moreAction() {
        guard let host else { return }
        if !host.inspector.isVisible {
            host.inspector.toggleVisibility()
        }
        host.inspector.model.tab = .style
    }

    private func swatchImage(_ hex: String) -> NSImage {
        let size = NSSize(width: 14, height: 14)
        let image = NSImage(size: size)
        image.lockFocus()
        swatchColor(hex).setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 3, yRadius: 3)
            .fill()
        image.unlockFocus()
        return image
    }

    /// `#RRGGBB` → `NSColor` for the menu swatches (unparsable → gray).
    private func swatchColor(_ hex: String) -> NSColor {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            return .systemGray
        }
        return NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

/// The model-frame → view-rect conversion the bar positions itself
/// with is inline above (the camera's `screenPoint`, the same math the
/// layer tree uses).

extension NSStackView {
    fileprivate static func separator() -> NSView {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.separatorColor.cgColor
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return line
    }
}
