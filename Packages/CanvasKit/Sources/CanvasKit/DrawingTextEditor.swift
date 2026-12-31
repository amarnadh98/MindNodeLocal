import AppKit
import MapCore
import MapRender

/// Inline text editing for shapes and bare text: a real `NSTextView`
/// right where the words will be. ⎋, ⌘⏎ or a click elsewhere commits;
/// ⏎ is a new line.
@MainActor
final class DrawingTextEditor: NSObject, NSTextViewDelegate {
    weak var board: DrawingBoard?
    private(set) var elementID: String?
    private var element: DrawElement?
    private var isNew = false
    private var view: DrawingTextView?
    /// How much lower the drawn words start than TextKit would put them.
    private var drop: CGFloat = 0

    var isEditing: Bool { elementID != nil }

    /// `isNew`: the element is not in the document yet (the text tool);
    /// it is added on commit, and dropped if left empty.
    func begin(_ element: DrawElement, isNew: Bool) {
        guard let board, let canvas = board.canvas else { return }
        commit()
        self.element = element
        elementID = element.id
        self.isNew = isNew
        let view = DrawingTextView(frame: .zero)
        view.delegate = self
        view.onCommit = { [weak self] in self?.commit() }
        view.isRichText = false
        // A line is still drawn under the words until they are committed.
        view.drawsBackground = element.kind.isLinear
        view.backgroundColor =
            canvas.scene.flatMap { NSColor(cgColor: $0.canvasColor) } ?? .textBackgroundColor
        view.allowsUndo = true
        view.isVerticallyResizable = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.string = element.text ?? ""
        view.setAccessibilityLabel("Text of \(DrawTool.title(of: element.kind))")
        self.view = view
        canvas.addSubview(view)
        applyLook()
        syncPosition()
        canvas.window?.makeFirstResponder(view)
        view.selectAll(nil)
        board.refresh()
        board.onChange?()
    }

    func commit() {
        guard let element, let view, let board else { return }
        let text = view.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let wasNew = isNew
        elementID = nil
        self.element = nil
        self.view = nil
        view.onCommit = nil
        if let canvas = board.canvas, canvas.window?.firstResponder === view {
            canvas.window?.makeFirstResponder(canvas)
        }
        view.removeFromSuperview()

        var updated = element
        updated.text = text.isEmpty ? nil : text
        SketchText.fit(&updated)
        var all = board.elements
        if wasNew {
            guard !text.isEmpty else { return board.refresh() }
            all.append(updated)
        } else if let index = all.firstIndex(where: { $0.id == element.id }) {
            if element.kind == .text, text.isEmpty {
                board.delete([element.id], name: "Delete Text")
                return
            }
            // Only the words (and the room they need) changed here.
            all[index].text = updated.text
            all[index].style = updated.style
            all[index].x = updated.x
            all[index].y = updated.y
            all[index].width = updated.width
            all[index].height = updated.height
        }
        board.commit(all, name: "Edit Text")
        if wasNew { board.select([element.id]) }
        board.updateChrome()
        board.onChange?()
    }

    /// The style panel changed the look while text is being typed.
    func restyle(_ change: (inout DrawStyle) -> Void) {
        guard element != nil else { return }
        element.map { old in
            var new = old
            change(&new.style)
            element = new
        }
        applyLook()
        syncPosition()
    }

    var editedStyle: DrawStyle? { element?.style }

    func sceneDidChange() {
        guard let elementID, !isNew else { return }
        if board?.elements.contains(where: { $0.id == elementID }) != true {
            // Undone or deleted underneath the editor.
            let view = view
            self.elementID = nil
            element = nil
            self.view = nil
            view?.onCommit = nil
            view?.removeFromSuperview()
        } else {
            growShape()
            syncPosition()
        }
    }

    private func applyLook() {
        guard let element, let view, let canvas = board?.canvas else { return }
        let variant = canvas.scene?.variant ?? canvas.effectiveVariant
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment =
            switch element.style.align {
            case .left: .left
            case .center: .center
            case .right: .right
            }
        let font = SketchText.font(element.style) as NSFont
        // The drawn lines' own spacing, so the words do not move when done.
        let metrics = SketchText.lineMetrics(element.style)
        let color =
            NSColor(cgColor: SketchRenderer.textColor(element, variant: variant)) ?? .labelColor
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
        ]
        for _ in 0..<2 {
            let typed = Self.lineMetrics(attributes)
            let height =
                (paragraph.minimumLineHeight > 0 ? paragraph.minimumLineHeight : typed.pitch)
                + metrics.pitch - typed.pitch
            paragraph.minimumLineHeight = height
            paragraph.maximumLineHeight = height
        }
        drop = metrics.first - Self.lineMetrics(attributes).first
        view.typingAttributes = attributes
        view.insertionPointColor = color
        view.textStorage?.setAttributes(
            attributes, range: NSRange(location: 0, length: view.textStorage?.length ?? 0))
    }

    /// The same two measures for TextKit, which adds a face's own leading
    /// to the line height it is given.
    private static func lineMetrics(
        _ attributes: [NSAttributedString.Key: Any]
    ) -> (pitch: CGFloat, first: CGFloat) {
        let content = NSTextContentStorage()
        let layout = NSTextLayoutManager()
        layout.textContainer = NSTextContainer(size: CGSize(width: 1_000, height: 10_000))
        content.addTextLayoutManager(layout)
        content.attributedString = NSAttributedString(string: "x\nx", attributes: attributes)
        var baselines: [CGFloat] = []
        layout.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { fragment in
            for line in fragment.textLineFragments {
                baselines.append(
                    fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y)
            }
            return true
        }
        guard baselines.count > 1 else { return (0, 0) }
        return (baselines[1] - baselines[0], baselines[0])
    }

    func syncPosition() {
        guard var shown = element, let view, let canvas = board?.canvas else { return }
        let camera = canvas.camera
        shown.text = view.string.isEmpty ? " " : view.string
        SketchText.fit(&shown)
        var box = SketchText.box(for: shown)
        if shown.kind.isLinear {
            let center = board?.placedDrawing(shown.id)?.labelCenter ?? .zero
            box = SketchText.labelBox(shown.text ?? " ", style: shown.style, around: center)
                .insetBy(dx: -CGFloat(shown.style.fontSize) / 2, dy: 0)
        }
        if shown.kind == .text {
            // Room for the next character, kept where the alignment needs it.
            let room = CGFloat(shown.style.fontSize)
            box.size.width += room
            if shown.style.align == .right { box.origin.x -= room }
        }
        // The same slack the drawn words have on every side.
        box = box.insetBy(dx: -SketchText.slack, dy: -2).offsetBy(dx: 0, dy: drop)
        // Typed where it will stand: turned about the shape's middle.
        let middle = CGPoint(x: box.midX, y: box.midY).applying(shown.turn)
        box.origin = CGPoint(x: middle.x - box.width / 2, y: middle.y - box.height / 2)
        view.frameRotation = 0
        view.frame = CGRect(
            origin: camera.screenPoint(for: box.origin),
            size: CGSize(width: box.width * camera.scale, height: box.height * camera.scale))
        // Laid out at full size and only shown at the camera's zoom, as the
        // drawn words are: both break into the same lines.
        view.setBoundsSize(box.size)
        view.textContainer?.size = CGSize(width: box.width, height: .greatestFiniteMagnitude)
        view.needsDisplay = true
        guard let angle = shown.angle else { return }
        // Turned about its own middle. `frameCenterRotation` would take that
        // from the bounds, which are not the frame's size when zoomed.
        view.frameRotation = angle * 180 / .pi
        let now = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: canvas)
        let wanted = camera.screenPoint(for: middle)
        view.setFrameOrigin(
            CGPoint(x: view.frame.origin.x + wanted.x - now.x, y: view.frame.origin.y + wanted.y - now.y))
    }

    /// The outline keeps up with the words: a shape takes the size it will
    /// have once they are committed, and gives it back when they go.
    private func growShape() {
        guard var shown = element, let view, !isNew, shown.kind.isShape else { return }
        shown.text = view.string
        SketchText.fit(&shown)
        board?.preview(shown)
    }

    func textDidChange(_ notification: Notification) {
        growShape()
        syncPosition()
    }

    func textDidEndEditing(_ notification: Notification) { commit() }
}

final class DrawingTextView: NSTextView {
    var onCommit: (() -> Void)?
    /// Typing undo stays inside the session, like the node editor's: the
    /// document records one step per finished edit.
    private let sessionUndoManager = UndoManager()
    override var undoManager: UndoManager? { sessionUndoManager }

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if event.keyCode == 53 || (isReturn && event.modifierFlags.contains(.command)) {
            onCommit?()
            return
        }
        super.keyDown(with: event)
    }

    /// The menu owns plain ⏎, ⇥, ⎋ and ⌫ (create, deselect, delete) and
    /// ⌘A; while text is being typed they belong to the text.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let owned: Set<UInt16> = [36, 76, 48, 53, 51, 117]
        if window?.firstResponder === self, event.modifierFlags.contains(.command),
            event.charactersIgnoringModifiers == "a"
        {
            selectAll(nil)
            return true
        }
        if window?.firstResponder === self, owned.contains(event.keyCode),
            event.modifierFlags.isDisjoint(with: [.option, .control])
        {
            keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
