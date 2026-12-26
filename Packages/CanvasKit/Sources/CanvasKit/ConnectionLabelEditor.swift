import AppKit
import CoreGraphics
import MapCore
import MapRender

/// The inline connection-label editor (F-REL-1): one plain `NSTextView`
/// overlay positioned at the label's screen rect — the same overlay
/// approach the node editor uses (SPEC §11.4, ADR-0006): camera-scaled
/// geometry, real text editing, ONE commit as ONE command. The overlay
/// never touches the model; the commit closure hands the host the
/// connection id and text.
@MainActor
public final class ConnectionLabelEditor {
    /// The label edit in progress, if any.
    public private(set) var connectionID: String?
    /// The commit sink: called once with the edited connection id and
    /// the label text (empty text clears the label).
    public var onCommit: ((String, String) -> Void)?

    private var textView: LabelTextView?
    weak var canvas: CanvasView?

    public var isEditing: Bool { connectionID != nil }

    /// The label being replaced; the box never gets narrower than it, so
    /// it stays covered.
    private var original = ""

    /// Opens the editor on `connectionID`'s label, styled like the node
    /// editor's overlay.
    public func begin(
        connectionID: String, text: String,
        onCommit: @escaping (String, String) -> Void
    ) {
        guard let canvas else { return }
        commit()
        self.connectionID = connectionID
        self.onCommit = onCommit
        original = text

        let font = Self.nsFont(for: RelationRenderer.connectionLabelFont)
        let view = LabelTextView(frame: .zero)
        view.editor = self
        // The drawn label's own line height, so its text does not move.
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.25
        paragraph.alignment = .center
        view.defaultParagraphStyle = paragraph
        view.typingAttributes = [
            .font: font, .foregroundColor: NSColor.controlTextColor, .paragraphStyle: paragraph,
        ]
        view.backgroundColor = .textBackgroundColor
        view.drawsBackground = true
        view.insertionPointColor = .controlAccentColor
        view.isRichText = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = Self.padding
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.wantsLayer = true
        view.layer?.cornerRadius = 4
        view.layer?.borderWidth = 1.5
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        view.textStorage?.setAttributedString(
            NSAttributedString(string: text, attributes: view.typingAttributes))
        canvas.addSubview(view)
        textView = view
        syncPosition()
        canvas.window?.makeFirstResponder(view)
        view.selectAll(nil)
    }

    /// Ends the session and delivers the commit (exactly once per
    /// session — the text view calls this on every end-editing event).
    public func commit() {
        guard let id = connectionID else { return }
        let text = textView?.string ?? ""
        connectionID = nil
        let sink = onCommit
        onCommit = nil
        textView?.removeFromSuperview()
        textView = nil
        sink?(id, text)
        // Return focus to the canvas so the keys keep working.
        if let canvas, canvas.window?.firstResponder != canvas {
            canvas.window?.makeFirstResponder(canvas)
        }
    }

    static let padding = NSSize(width: 8, height: 4)

    /// Centers the box on the label's place, at the camera's zoom: called
    /// as the camera moves, the map changes and the text grows.
    func syncPosition() {
        guard let textView, let canvas,
            let connection = canvas.scene?.connections.first(where: { $0.id == connectionID })
        else { return }
        func size(of text: String) -> CGSize {
            SceneRenderer.sharedMeasurer.nodeTitleSize(
                NodeTitle(text: text.isEmpty ? " " : text), font: RelationRenderer.connectionLabelFont, maxWidth: 400)
        }
        let draft = size(of: textView.string)
        let old = size(of: original)
        // Room for the caret after the last letter, and for a first word.
        let text = CGSize(width: max(draft.width, old.width, 48) + 2, height: max(draft.height, old.height))
        let box = CGSize(width: text.width + 2 * Self.padding.width, height: text.height + 2 * Self.padding.height)
        let camera = canvas.camera
        let center = camera.screenPoint(for: connection.labelPosition)
        textView.frame = CGRect(
            x: center.x - box.width * camera.scale / 2, y: center.y - box.height * camera.scale / 2,
            width: box.width * camera.scale, height: box.height * camera.scale)
        textView.setBoundsSize(box)
        textView.textContainer?.size = CGSize(width: text.width, height: .greatestFiniteMagnitude)
        textView.needsDisplay = true
    }

    static func nsFont(for font: FontSpec) -> NSFont {
        let weight = NSFont.Weight(rawValue: font.weight)
        if font.monospace {
            return NSFont.monospacedSystemFont(ofSize: font.size, weight: weight)
        }
        if font.family == FontSpec.roundedFamily {
            return unsafeBitCast(font.ctFont, to: NSFont.self)
        }
        if let family = font.family, let named = NSFont(name: family, size: font.size) {
            return named
        }
        return NSFont.systemFont(ofSize: font.size, weight: weight)
    }
}

/// The label's text view: commits on ⏎/⎋/focus loss — a plain single
/// line edit.
@MainActor
private final class LabelTextView: NSTextView, CanvasInternalDragSource {
    weak var editor: ConnectionLabelEditor?

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case "\r", "\u{1b}":
            editor?.commit()
        default:
            super.keyDown(with: event)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        editor?.syncPosition()
    }

    override func resignFirstResponder() -> Bool {
        if editor?.isEditing == true {
            editor?.commit()
        }
        return super.resignFirstResponder()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The label editor owns clicks inside itself; nothing else in
        // this subview hierarchy intervenes.
        super.hitTest(point)
    }
}
