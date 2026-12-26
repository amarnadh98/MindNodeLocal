import AppKit
import MapRender
import MapStudy

/// The study session surface (F-STD-4): breadcrumb above, the card in
/// the map's theme typography, "Show Answer", the answer children
/// animating in one by one, grade buttons with next-interval labels,
/// the corner minimap and the session summary.
///
/// The view is deliberately dumb: the controller pushes card content,
/// reveal commands and labels; key presses and buttons flow back through
/// closures. VoiceOver reads every piece — card, answers, grades and
/// the summary are real controls and static text with labels.
///
/// The card and its answers share one scrolling column, centred while it
/// fits; the buttons keep one place at the bottom.
@MainActor
final class StudySessionView: NSView {
    struct Styling {
        let frontFont: NSFont
        let answerFont: NSFont
        let textColor: NSColor
        let backgroundColor: NSColor

        @MainActor
        static func standard(theme: MapRender.Theme, variant: ThemeVariant) -> Styling {
            Styling(
                frontFont: StudyTheme.frontFont(theme: theme, variant: variant),
                answerFont: StudyTheme.answerFont(theme: theme, variant: variant),
                textColor: StudyTheme.textColor(theme: theme, variant: variant),
                backgroundColor: StudyTheme.canvasColor(theme: theme, variant: variant))
        }
    }

    /// Keyboard/button routing back to the session controller.
    var onShowAnswer: (() -> Void)?
    var onGrade: ((Grade) -> Void)?
    var onCancel: (() -> Void)?
    var onDone: (() -> Void)?

    private let breadcrumbField = NSTextField(labelWithString: "")
    private let frontField = NSTextField(wrappingLabelWithString: "")
    private let progressField = NSTextField(labelWithString: "")
    private let showAnswerButton = NSButton(title: "Show Answer", target: nil, action: nil)
    private var gradeButtons: [NSButton] = []
    private(set) var answerFields: [NSTextField] = []
    private(set) var summaryFields: [NSTextField] = []
    private(set) var revealed = false

    let minimap = SessionMinimapView(frame: NSRect(origin: .zero, size: SessionMinimapView.preferredSize))
    let cardScroll = NSScrollView()
    private let column = FlippedColumn()
    private let doneButton = NSButton(title: "Done", target: nil, action: nil)

    private let styling: Styling

    init(frame frameRect: NSRect, styling: Styling) {
        self.styling = styling
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.backgroundColor = styling.backgroundColor.cgColor
        setFontSizes()

        breadcrumbField.textColor = .secondaryLabelColor
        breadcrumbField.alignment = .center
        breadcrumbField.font = .systemFont(ofSize: 13, weight: .regular)
        breadcrumbField.lineBreakMode = .byTruncatingHead
        frontField.alignment = .center
        frontField.maximumNumberOfLines = 0
        frontField.textColor = styling.textColor
        frontField.cell?.wraps = true
        progressField.textColor = .secondaryLabelColor
        progressField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        progressField.alignment = .right

        showAnswerButton.bezelStyle = .push
        showAnswerButton.bezelColor = .controlAccentColor
        showAnswerButton.toolTip = "Space"
        showAnswerButton.controlSize = .large
        showAnswerButton.font = .systemFont(ofSize: 15, weight: .semibold)
        showAnswerButton.action = #selector(showAnswerAction(_:))
        showAnswerButton.target = self
        showAnswerButton.setAccessibilityLabel("Show Answer")

        // F-STD-4: keys 1–4, Space = Good; the titles carry the
        // scheduler's next-interval preview ("Good · 4d").
        for grade in Grade.ascending {
            let button = NSButton(title: "", target: nil, action: nil)
            button.bezelStyle = .push
            button.controlSize = .large
            button.toolTip = grade == .good ? "3 or Space" : "\(grade.value)"
            button.font = .systemFont(ofSize: 14, weight: .medium)
            button.tag = grade.value
            button.action = #selector(gradeAction(_:))
            button.target = self
            button.isHidden = true
            gradeButtons.append(button)
        }

        doneButton.bezelStyle = .push
        doneButton.controlSize = .large
        doneButton.keyEquivalent = "\r"
        doneButton.action = #selector(doneAction(_:))
        doneButton.target = self
        doneButton.isHidden = true

        cardScroll.drawsBackground = false
        cardScroll.hasVerticalScroller = true
        cardScroll.autohidesScrollers = true
        cardScroll.documentView = column
        column.addSubview(breadcrumbField)
        column.addSubview(frontField)
        addSubview(cardScroll)
        addSubview(progressField)
        addSubview(showAnswerButton)
        gradeButtons.forEach(addSubview)
        addSubview(minimap)
        addSubview(doneButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private func setFontSizes() {
        frontField.font = styling.frontFont
    }

    // MARK: content pushes (from the controller)

    /// One card's front side: the breadcrumb context above, the card
    /// text centered (F-STD-1 front), the progress counter, and the
    /// answers hidden until Space.
    func setCard(front: String, breadcrumb: String, progress: String) {
        breadcrumbField.stringValue = breadcrumb
        frontField.stringValue = front
        progressField.stringValue = progress
        frontField.setAccessibilityLabel("Card, \(front)")
        revealCleanup()
        layoutCard()
        cardScroll.contentView.scroll(to: .zero)
    }

    /// The four grade buttons' next-interval labels ("Good · 4d").
    /// Tag → grade for the four buttons.
    static let gradesByTag: [Int: Grade] = [1: .again, 2: .hard, 3: .good, 4: .easy]

    func setGradeLabels(_ labels: [Grade: String]) {
        for button in gradeButtons {
            guard let grade = Self.gradesByTag[button.tag] else { continue }
            button.title = "\(gradeName(grade)) · \(labels[grade] ?? "")"
            button.setAccessibilityLabel("Grade \(gradeName(grade)), next interval \(labels[grade] ?? "")")
        }
    }

    /// Reveals the answer children one by one (§7.6: fade + 8 pt slide,
    /// 250 ms, staggered 60 ms; Reduce Motion collapses it) and brings
    /// the grade buttons up.
    func revealAnswers(_ lines: [String], reduceMotion: Bool) {
        revealed = true
        showAnswerButton.isHidden = true
        for button in gradeButtons {
            button.isHidden = false
        }
        let before = frontField.frame.minY
        answerFields = lines.map { line in
            let field = NSTextField(wrappingLabelWithString: line)
            field.alignment = .center
            field.textColor = styling.textColor
            field.font = styling.answerFont
            field.setAccessibilityLabel("Answer, \(line)")
            column.addSubview(field)
            return field
        }
        layoutCard()
        guard !reduceMotion else { return }
        let shift = before - frontField.frame.minY
        for field in [breadcrumbField, frontField] { slide(field, from: shift, after: 0, fades: false) }
        for (index, field) in answerFields.enumerated() {
            slide(field, from: 8, after: min(Double(index) * 0.06, 0.6), fades: true)
        }
    }

    /// Shows `view` arriving at its place, without moving the view itself.
    private func slide(_ view: NSView, from offset: CGFloat, after delay: TimeInterval, fades: Bool) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        func animate(_ key: String, from start: CGFloat, to end: CGFloat) {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = start
            animation.toValue = end
            animation.duration = 0.25
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
            animation.fillMode = .backwards
            layer.add(animation, forKey: "reveal-\(key)")
        }
        animate("transform.translation.y", from: offset, to: 0)
        if fades { animate("opacity", from: 0, to: 1) }
    }

    /// Clears the answer area and hides the grade buttons (next card).
    private func revealCleanup() {
        revealed = false
        showAnswerButton.isHidden = false
        for button in gradeButtons {
            button.isHidden = true
        }
        for field in answerFields {
            field.removeFromSuperview()
        }
        answerFields = []
        for field in summaryFields {
            field.removeFromSuperview()
        }
        summaryFields = []
        doneButton.isHidden = true
        cardScroll.isHidden = false
        progressField.isHidden = false
        minimap.isHidden = false
    }

    /// The end-of-session summary (F-STD-4: reviewed, accuracy, time,
    /// streak) replacing the card.
    func showSummary(_ lines: [String]) {
        revealCleanup()
        showAnswerButton.isHidden = true
        cardScroll.isHidden = true
        progressField.isHidden = true
        minimap.isHidden = true
        for (index, line) in lines.enumerated() {
            let field = NSTextField(labelWithString: line)
            field.alignment = .center
            field.font =
                index == 0
                ? .systemFont(ofSize: 24, weight: .semibold) : .systemFont(ofSize: 16, weight: .regular)
            field.textColor = index == 0 ? styling.textColor : .secondaryLabelColor
            field.setAccessibilityLabel(line)
            addSubview(field)
            summaryFields.append(field)
        }
        doneButton.isHidden = false
        needsLayout = true
    }

    /// Nothing to show (F-ONB-3): either all is learned for today, or
    /// there are no cards at all and this says how to get some.
    func showEmptyState(hasCards: Bool, dueOnly: Bool) {
        if hasCards {
            showSummary(["Nothing due — you're all caught up.", "Come back tomorrow, or study another map."])
        } else if dueOnly {
            showSummary(["No study decks yet", "Select a branch and choose Study ▸ Make Study Deck."])
        } else {
            showSummary(["No cards yet", "A node becomes a card once it has children or a note."])
        }
    }

    // MARK: layout

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height

        progressField.frame = NSRect(x: width - 130, y: 12, width: 118, height: 16)
        minimap.frame.origin = NSPoint(x: width - minimap.frame.width - 16, y: 34)
        showAnswerButton.frame = NSRect(x: width / 2 - 80, y: height - 56, width: 160, height: 32)
        layoutCard()
        layoutGradeButtons(width: width, height: height)

        var summaryY: CGFloat = height / 2 - 40
        for field in summaryFields {
            field.sizeToFit()
            field.frame.origin = NSPoint(x: width / 2 - field.frame.width / 2, y: summaryY)
            summaryY += field.frame.height + 14
        }
        if !doneButton.isHidden {
            doneButton.frame = NSRect(x: width / 2 - 50, y: summaryY + 8, width: 100, height: 32)
        }
    }

    /// The breadcrumb, the front and the answers in one column: centred
    /// while they fit, scrolling when they don't.
    private func layoutCard() {
        let columnWidth = min(bounds.width - 96, 640)
        let clearsMinimap = bounds.midX + columnWidth / 2 < bounds.width - minimap.frame.width - 24
        let top = clearsMinimap ? 40 : 34 + minimap.frame.height + 12
        cardScroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top - 72, 0))
        let fields = [breadcrumbField, frontField] + answerFields
        let gaps: [CGFloat] = [8, 24] + answerFields.map { _ in 10 }
        let heights = fields.map { field in
            field.stringValue.isEmpty
                ? 0
                : field.sizeThatFits(NSSize(width: columnWidth, height: .greatestFiniteMagnitude)).height.rounded(.up)
        }
        let total = zip(heights, gaps).reduce(0) { $0 + $1.0 + $1.1 }
        let room = cardScroll.contentSize
        column.frame = NSRect(x: 0, y: 0, width: room.width, height: max(total, room.height))
        var y = max((room.height - total) / 2, 0)
        for (index, field) in fields.enumerated() {
            field.frame = NSRect(
                x: (bounds.width - columnWidth) / 2, y: y.rounded(), width: columnWidth, height: heights[index])
            y += heights[index] + gaps[index]
        }
    }

    private func layoutGradeButtons(width: CGFloat, height: CGFloat) {
        let buttonWidth: CGFloat = 110
        let spacing: CGFloat = 12
        let total = CGFloat(gradeButtons.count) * buttonWidth + spacing * CGFloat(gradeButtons.count - 1)
        let originX = (width - total) / 2
        for (index, button) in gradeButtons.enumerated() {
            button.frame = NSRect(
                x: originX + CGFloat(index) * (buttonWidth + spacing), y: height - 56,
                width: buttonWidth, height: 32)
        }
    }

    // MARK: events

    override func keyDown(with event: NSEvent) {
        let characters = event.charactersIgnoringModifiers ?? ""
        let modifiers = event.modifierFlags
        switch (characters, modifiers.contains(.command)) {
        case (" ", false):
            onShowAnswer?()
        case ("1", false):
            onGrade?(.again)
        case ("2", false):
            onGrade?(.hard)
        case ("3", false):
            onGrade?(.good)
        case ("4", false):
            onGrade?(.easy)
        case ("\u{F700}", _), ("\u{F701}", _):
            let clip = cardScroll.contentView
            let step: CGFloat = characters == "\u{F700}" ? -60 : 60
            let end = max(column.frame.height - clip.bounds.height, 0)
            clip.scroll(to: NSPoint(x: 0, y: min(max(clip.bounds.minY + step, 0), end)))
            cardScroll.reflectScrolledClipView(clip)
        case ("\u{1b}", _):
            onCancel?()
        default:
            super.keyDown(with: event)
        }
    }

    @objc private func showAnswerAction(_ sender: Any?) {
        onShowAnswer?()
    }

    @objc private func gradeAction(_ sender: Any?) {
        guard let tag = (sender as? NSButton)?.tag else { return }
        switch tag {
        case 1: onGrade?(.again)
        case 2: onGrade?(.hard)
        case 3: onGrade?(.good)
        case 4: onGrade?(.easy)
        default: break
        }
    }

    @objc private func doneAction(_ sender: Any?) {
        onDone?()
    }

    // MARK: grade naming

    private func gradeName(_ grade: Grade) -> String {
        switch grade {
        case .again: "Again"
        case .hard: "Hard"
        case .good: "Good"
        case .easy: "Easy"
        }
    }
}

private final class FlippedColumn: NSView {
    override var isFlipped: Bool { true }
}
