import AppKit

/// The live Markdown text view (F-CNT-1): a TextKit 2 `NSTextView`
/// that restyles its text after every change, and reports focus loss so
/// the editing session commits before a click-away can lose text.
/// Typing undo is local to the note editor — it must never land on the
/// document's undo manager, where it would shadow the session's one
/// `setNote` step (F-DOC-2).
@MainActor
final class MarkdownNoteTextView: NSTextView {
    var onFocusLoss: (() -> Void)?

    private let sessionUndoManager = UndoManager()
    override var undoManager: UndoManager? { sessionUndoManager }

    /// TextKit 2's object graph: the content storage owns the layout
    /// manager, which owns the container the text view is built with.
    private let noteContentStorage: NSTextContentStorage
    private let noteLayoutManager: NSTextLayoutManager

    init() {
        let contentStorage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        let container = NSTextContainer(
            size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.textContainer = container
        contentStorage.addTextLayoutManager(layoutManager)
        noteContentStorage = contentStorage
        noteLayoutManager = layoutManager
        super.init(frame: .zero, textContainer: container)
        drawsBackground = false
        isRichText = true
        allowsUndo = true
        isVerticallyResizable = true
        isHorizontallyResizable = false
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainerInset = NSSize(width: 10, height: 10)
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        textContainer?.containerSize = NSSize(
            width: 0, height: CGFloat.greatestFiniteMagnitude)
        // Markdown needs its literal characters: smart quotes/dashes
        // would silently change the stored source.
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        setAccessibilityLabel("Note")
        setAccessibilityRole(.textArea)
        font = NSFont.systemFont(ofSize: MarkdownNoteStyler.baseFontSize)
        textColor = .labelColor
        insertionPointColor = .labelColor
        typingAttributes = MarkdownNoteStyler.baseAttributes()
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func resignFirstResponder() -> Bool {
        onFocusLoss?()
        return super.resignFirstResponder()
    }

    /// Applies the live Markdown styling without moving the caret.
    func restyle() {
        guard let storage = textStorage else { return }
        MarkdownNoteStyler.apply(to: storage)
        updateTypingAttributes()
    }

    /// Restyles only the paragraph(s) one edit touched (expanded to the
    /// enclosing fenced code block). `editedRange` is the pre-edit
    /// affected range from `shouldChangeTextIn`; nil falls back to the
    /// full document (undo, programmatic paths).
    func restyle(editedRange: NSRange?) {
        guard let storage = textStorage else { return }
        MarkdownNoteStyler.apply(to: storage, editedRange: editedRange)
        updateTypingAttributes()
    }

    /// Replaces the text programmatically (selection/undo refresh).
    /// The text view's local typing undo stack is cleared too: an
    /// external replace is not a typing step, and keeping the old
    /// actions would let ⌘Z undo into pre-replace text that no longer
    /// matches the session's one `setNote` step (F-DOC-2).
    func replaceText(_ text: String, keepingSelection: Bool) {
        let selected = selectedRange()
        string = text
        if let storage = textStorage {
            undoManager?.removeAllActions(withTarget: storage)
        }
        restyle()
        guard keepingSelection, selected.location <= (text as NSString).length else {
            setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            return
        }
        setSelectedRange(
            NSRange(location: selected.location, length: min(selected.length, text.utf16.count - selected.location)))
    }

    private func updateTypingAttributes() {
        guard let storage = textStorage else { return }
        typingAttributes = MarkdownNoteStyler.typingAttributes(
            for: storage, at: selectedRange().location)
    }
}

/// The shared note editor surface (F-CNT-1): a header naming the node,
/// an optional Detach button (popover), the live Markdown text view and
/// the sidebar's empty state. Popover, floating window and Notes
/// sidebar all host this ONE editor so styling, keyboard, undo and
/// accessibility behave identically everywhere.
@MainActor
final class NoteEditorViewController: NSViewController, NSTextViewDelegate {
    enum Chrome {
        case popover
        case window
        case sidebar
    }

    var onTextChange: ((String) -> Void)?
    var onFocusLoss: (() -> Void)?
    var onDetach: (() -> Void)?

    private let chrome: Chrome
    private let titleLabel = NSTextField(labelWithString: "Note")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let detachButton = NSButton(title: "Detach", target: nil, action: nil)
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let textView = MarkdownNoteTextView()
    private(set) var showsEmptyState = false

    var text: String {
        get { textView.string }
        set { textView.replaceText(newValue, keepingSelection: false) }
    }

    var isEditing: Bool {
        textView.window?.firstResponder === textView
    }

    init(chrome: Chrome) {
        self.chrome = chrome
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func loadView() {
        let root = NSView()

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .tertiaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let header = NSStackView(views: [titleLabel, subtitleLabel])
        header.orientation = .horizontal
        header.alignment = .firstBaseline
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false
        header.setHuggingPriority(.defaultLow, for: .horizontal)

        detachButton.translatesAutoresizingMaskIntoConstraints = false
        detachButton.target = self
        detachButton.action = #selector(detachAction(_:))
        detachButton.bezelStyle = .accessoryBarAction
        detachButton.controlSize = .small
        detachButton.font = .systemFont(ofSize: 11)
        detachButton.toolTip = "Detach the note into a floating window"
        detachButton.setAccessibilityLabel("Detach note")
        detachButton.isHidden = chrome != .popover

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = textView
        textView.frame = NSRect(x: 0, y: 0, width: 320, height: 260)
        textView.autoresizingMask = [.width]
        textView.delegate = self

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.alignment = .center
        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.isHidden = true

        root.addSubview(header)
        root.addSubview(detachButton)
        root.addSubview(scrollView)
        root.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 9),
            header.trailingAnchor.constraint(lessThanOrEqualTo: detachButton.leadingAnchor, constant: -8),
            detachButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            detachButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 7),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -24),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The popover/window define their own sizes; the sidebar fills
        // the split item.
        if chrome == .sidebar {
            view.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        }
    }

    func configure(nodeTitle: String?, text: String) {
        setNodeSubtitle(nodeTitle ?? "")
        showEmptyState(false)
        textView.replaceText(text, keepingSelection: false)
    }

    /// The node a note belongs to changed (title edit, external rename):
    /// update the header without touching the text or caret. The text
    /// view's accessibility label carries the node so VoiceOver says
    /// which note is being edited.
    func setNodeSubtitle(_ title: String) {
        subtitleLabel.stringValue = title
        subtitleLabel.isHidden = title.isEmpty
        textView.setAccessibilityLabel(title.isEmpty ? "Note" : "Note for \(title)")
    }

    /// Refreshes the text after an external model change (undo, AI,
    /// another surface). The caller has already reconciled the session
    /// baseline; this only applies the text (no-op when unchanged) and
    /// preserves the caret. It is safe while the editor is focused: the
    /// session guarantees there are no pending local edits to clobber.
    func refreshText(_ text: String) {
        guard textView.string != text else { return }
        textView.replaceText(text, keepingSelection: true)
    }

    func showEmptyState(_ empty: Bool, message: String = "Select a node to see its note.") {
        showsEmptyState = empty
        scrollView.isHidden = empty
        if empty {
            setNodeSubtitle("")
        }
        detachButton.isHidden = empty || chrome != .popover
        emptyLabel.stringValue = message
        emptyLabel.isHidden = !empty
        titleLabel.stringValue = empty ? "Notes" : "Note"
    }

    func focusEditor() {
        guard !showsEmptyState else { return }
        view.window?.makeFirstResponder(textView)
    }

    @objc private func detachAction(_ sender: Any?) {
        onFocusLoss?()
        onDetach?()
    }

    // MARK: NSTextViewDelegate

    /// The range the user's next edit affects (pre-edit coordinates).
    /// `textDidChange` uses it to restyle only that paragraph.
    private var pendingEditRange: NSRange?

    func textView(
        _ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
        replacementString: String?
    ) -> Bool {
        pendingEditRange = affectedCharRange
        return true
    }

    func textDidChange(_ notification: Notification) {
        // IME safety: during marked-text composition (Chinese, Japanese,
        // Korean, dictation) the storage holds provisional text. Skip
        // both the restyle and the session update until the composition
        // commits, when textDidChange fires again with the final string.
        guard !textView.hasMarkedText() else { return }
        let edited = pendingEditRange
        pendingEditRange = nil
        textView.restyle(editedRange: edited)
        onTextChange?(textView.string)
    }

    func textDidEndEditing(_ notification: Notification) {
        onFocusLoss?()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if let storage = textView.textStorage {
            textView.typingAttributes = MarkdownNoteStyler.typingAttributes(
                for: storage, at: textView.selectedRange().location)
        }
    }

    /// Notes are editable, so AppKit does not open link attributes on a
    /// plain click; ⌘-click is the standard editing-surface gesture and
    /// opens the URL in the default browser (F-CNT-1).
    func textView(
        _ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int
    ) -> Bool {
        guard NSEvent.modifierFlags.contains(.command) else { return false }
        let url: URL? =
            switch link {
            case let value as URL: value
            case let value as String: URL(string: value)
            default: nil
            }
        guard let url, NSWorkspace.shared.open(url) else { return false }
        return true
    }
}
