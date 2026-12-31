import AppKit
import CanvasKit
import MapCore
import SwiftUI

/// One immutable view of the slide-authoring state the sidebar
/// renders; rebuilt by the host after every store change.
struct SlidesSnapshot: Equatable {
    var decks: [Presentation] = []
    var selectedDeck: Int = 0
    var selectedSlide: Int?
    var recordingBuild: [String]?
    var recordingActive: Bool { recordingBuild != nil }

    static let empty = SlidesSnapshot()
}

/// Every authored action the sidebar can perform; the host implements
/// them as single grouped commands (F-PRE-2: one undo step each).
/// The closures are `@MainActor` so the value stays `Sendable` through
/// SwiftUI's bindings under strict concurrency.
struct SlidesUIActions: Sendable {
    var addSlide: @MainActor () -> Void = {}
    var deleteSlide: @MainActor (Int) -> Void = { _ in }
    var duplicateSlide: @MainActor (Int) -> Void = { _ in }
    /// By slide id: an edit can land after the list has changed.
    var renameSlide: @MainActor (String, String) -> Void = { _, _ in }
    var setNotes: @MainActor (String, String) -> Void = { _, _ in }
    var updateSlide: @MainActor (Int) -> Void = { _ in }
    var moveSlide: @MainActor (Int, Int) -> Void = { _, _ in }
    var revealChildrenOneByOne: @MainActor (Int) -> Void = { _ in }
    var clearBuild: @MainActor (Int) -> Void = { _ in }
    var startRecording: @MainActor () -> Void = {}
    var stopRecording: @MainActor (Bool) -> Void = { _ in }
    var newDeck: @MainActor () -> Void = {}
    var renameDeck: @MainActor (String) -> Void = { _ in }
    var deleteDeck: @MainActor () -> Void = {}
    var selectDeck: @MainActor (Int) -> Void = { _ in }
    var selectSlide: @MainActor (Int?) -> Void = { _ in }
    var presentNow: @MainActor () -> Void = {}
}

/// The Slides sidebar (F-PRE-2/3): a leading pane in the window's shared
/// split, hidden by default.
@MainActor
final class SlidesSidebarController {
    static let width: CGFloat = 280

    private let pane = NSViewController()
    private var hosting: NSHostingView<SlidesSidebarView>!
    private(set) var isVisible = false
    private(set) var selectedDeck = 0
    private(set) var selectedSlide: Int?
    /// The in-progress custom build recording (F-PRE-3): node ids in
    /// click order, committed as ONE command.
    private(set) var buildRecording: [String]?

    init() {
        let panel = NSVisualEffectView()
        panel.material = .sidebar
        panel.blendingMode = .behindWindow
        hosting = NSHostingView(rootView: SlidesSidebarView(snapshot: .empty, actions: SlidesUIActions()))
        hosting.sizingOptions = []
        hosting.frame = panel.bounds
        hosting.autoresizingMask = [.width, .height]
        panel.addSubview(hosting)
        pane.view = panel
    }

    func toggle(in panes: InspectorPaneController) {
        isVisible.toggle()
        panes.showSlidesPane(isVisible ? pane : nil)
    }

    /// True when a build-order recording is running (the host forwards
    /// canvas clicks into it).
    var isRecordingBuild: Bool { buildRecording != nil }

    /// A canvas selection during recording (F-PRE-3: "custom build
    /// order chosen by clicking nodes in sequence"). The host refreshes
    /// the snapshot afterwards.
    func recordSelection(_ ids: Set<String>) {
        buildRecording?.append(contentsOf: ids.sorted())
    }

    func startRecording() {
        guard buildRecording == nil else { return }
        buildRecording = []
    }

    /// `commit` finishes the recording into the selected slide's
    /// build list; otherwise the draft is dropped. The host refreshes
    /// and performs the command.
    func stopRecording(commit: Bool) -> [String]? {
        let draft = buildRecording
        buildRecording = nil
        return commit ? draft : nil
    }

    func select(deck: Int) {
        selectedDeck = deck
        selectedSlide = nil
    }

    func selectSlide(_ index: Int?) {
        selectedSlide = index
    }

    /// Rebuilds the snapshot from the model and re-renders.
    func refresh(model: MapModel?, actions: SlidesUIActions) {
        var snapshot = SlidesSnapshot()
        if let model {
            snapshot.decks = model.presentations ?? []
            if snapshot.decks.isEmpty {
                selectedDeck = 0
                selectedSlide = nil
            }
            selectedDeck = min(selectedDeck, max(snapshot.decks.count - 1, 0))
        }
        snapshot.selectedDeck = selectedDeck
        snapshot.selectedSlide = selectedSlide
        snapshot.recordingBuild = buildRecording
        hosting.rootView = SlidesSidebarView(snapshot: snapshot, actions: actions)
    }
}

/// The sidebar's SwiftUI face. Purely presentational: it renders a
/// `SlidesSnapshot` and calls `SlidesUIActions`; all state lives in
/// the host controller so a store change simply rebuilds the
/// snapshot.
struct SlidesSidebarView: View {
    let snapshot: SlidesSnapshot
    let actions: SlidesUIActions
    @State private var detailHeight: CGFloat = 260

    private var deck: Presentation? {
        snapshot.decks.indices.contains(snapshot.selectedDeck)
            ? snapshot.decks[snapshot.selectedDeck] : nil
    }

    var body: some View {
        VStack(spacing: 8) {
            if let deck {
                header
                CommitField(title: "Presentation name", value: deck.name, commit: actions.renameDeck)
                    .id(deck.id)
                HStack {
                    Button("Add Slide", action: actions.addSlide)
                        .buttonStyle(.borderedProminent)
                    Spacer()
                    Button("Present", action: actions.presentNow)
                        .buttonStyle(.bordered)
                        .disabled(deck.slides.isEmpty)
                }
                Divider()
            }
            if let deck {
                slideList(deck)
                // In a short window the details scroll; the list and the
                // buttons above stay.
                if snapshot.selectedSlide != nil {
                    ScrollView {
                        slideDetail(deck)
                            .onGeometryChange(for: CGFloat.self, of: \.size.height) { detailHeight = $0 }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: detailHeight)
                    .layoutPriority(1)
                }
            } else {
                emptyState
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack {
            Picker("Presentation", selection: Binding(get: { snapshot.selectedDeck }, set: actions.selectDeck)) {
                ForEach(snapshot.decks.indices, id: \.self) { index in
                    Text(snapshot.decks[index].name).tag(index)
                }
            }
            .labelsHidden()
            Spacer()
            Menu {
                Button("New Presentation", action: actions.newDeck)
                Button("Delete Presentation", role: .destructive, action: actions.deleteDeck)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Presentation options")
        }
    }

    /// F-ONB-3's Slides empty state: designed — the symbol, the one
    /// sentence of guidance, and the door that fixes it.
    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.stack.badge.play")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No presentations yet")
                .font(.headline)
            Text("Capture the map as slides, then present it with one key per step.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("New Presentation", action: actions.newDeck)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func slideList(_ deck: Presentation) -> some View {
        List(
            selection: Binding(
                get: { snapshot.selectedSlide },
                set: { actions.selectSlide($0 ?? nil) }
            )
        ) {
            ForEach(deck.slides.indices, id: \.self) { index in
                HStack {
                    Text("\(index + 1).")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(deck.slides[index].title ?? "Slide \(index + 1)")
                        .lineLimit(1)
                    Spacer()
                    if !(deck.slides[index].build ?? []).isEmpty {
                        Image(systemName: "square.stack")
                            .foregroundStyle(.secondary)
                    }
                    if !(deck.slides[index].notes ?? "").isEmpty {
                        Image(systemName: "note.text")
                            .foregroundStyle(.secondary)
                    }
                }
                .tag(Optional(index))
            }
            .onMove { from, to in
                let fromIndex = from.first ?? 0
                actions.moveSlide(fromIndex, adjustedDestination(fromIndex, to))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(minHeight: 60)
        .overlay {
            if deck.slides.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("No slides yet — Add Slide captures the map as it looks now.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// List.onMove reports the destination slot *after* removal in
    /// practice; keep single moves stable either way.
    private func adjustedDestination(_ from: Int, _ to: Int) -> Int {
        to > from ? to - 1 : to
    }

    @ViewBuilder
    private func slideDetail(_ deck: Presentation) -> some View {
        if let index = snapshot.selectedSlide, deck.slides.indices.contains(index) {
            let slide = deck.slides[index]
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    CommitField(title: "Slide title", value: slide.title ?? "") {
                        actions.renameSlide(slide.id, $0)
                    }
                    Text("Speaker notes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    CommitEditor(label: "Speaker notes", value: slide.notes ?? "") {
                        actions.setNotes(slide.id, $0)
                    }
                    HStack {
                        Button("Update") { actions.updateSlide(index) }
                            .help("Capture the map as it looks now")
                        Spacer()
                        Button("Duplicate") { actions.duplicateSlide(index) }
                        Button("Delete") { actions.deleteSlide(index) }
                    }
                    Divider()
                    buildSection(index: index, slide: slide)
                }
            }
            .id(slide.id)
        }
    }

    private func buildSection(index: Int, slide: Slide) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Reveal children one by one") {
                    actions.revealChildrenOneByOne(index)
                }
                .disabled((slide.focus ?? []).isEmpty)
                Button("Clear") { actions.clearBuild(index) }
                    .disabled((slide.build ?? []).isEmpty)
            }
            if snapshot.recordingActive {
                HStack {
                    Text("Recording: \(snapshot.recordingBuild?.count ?? 0) steps")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Done") { actions.stopRecording(true) }
                        .buttonStyle(.borderedProminent)
                    Button("Cancel") { actions.stopRecording(false) }
                }
            } else {
                Button("Record Build Order…") { actions.startRecording() }
            }
            if let build = slide.build, !build.isEmpty {
                Text("Builds: \(build.count) step\(build.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One text field, one undo step: typing stays here until ⏎, leaving the
/// field, or the field going away.
private struct CommitField: View {
    let title: String
    let value: String
    let commit: @MainActor (String) -> Void
    @State private var draft: String
    @FocusState private var isFocused: Bool

    init(title: String, value: String, commit: @escaping @MainActor (String) -> Void) {
        self.title = title
        self.value = value
        self.commit = commit
        _draft = State(initialValue: value)
    }

    var body: some View {
        TextField(title, text: $draft)
            .textFieldStyle(.roundedBorder)
            .focused($isFocused)
            .onSubmit(save)
            .onChange(of: isFocused) { if !isFocused { save() } }
            .onChange(of: value) { draft = value }
            .onDisappear(perform: save)
    }

    private func save() {
        if draft != value { commit(draft) }
    }
}

/// The same for longer text, which is also kept after a short pause.
private struct CommitEditor: View {
    let label: String
    let value: String
    let commit: @MainActor (String) -> Void
    @State private var draft: String

    init(label: String, value: String, commit: @escaping @MainActor (String) -> Void) {
        self.label = label
        self.value = value
        self.commit = commit
        _draft = State(initialValue: value)
    }

    var body: some View {
        TextEditor(text: $draft)
            .font(.callout)
            .frame(minHeight: 64)
            .border(.quaternary)
            .accessibilityLabel(label)
            .task(id: draft) {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { save() }
            }
            .onChange(of: value) { draft = value }
            .onDisappear(perform: save)
    }

    private func save() {
        if draft != value { commit(draft) }
    }
}
