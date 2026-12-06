import AppKit
import CanvasKit
import MapCore
import MapIO
import MapRender
import MapStudy
import os

@MainActor
final class MapDocument: NSDocument {
    /// Posted after every successful save (F-LIB-3: the Library index
    /// observes it and reindexes the saved package incrementally).
    /// Nonisolated (plain `Sendable` values) so any context can observe.
    nonisolated static let didSaveNotification = Notification.Name("MapDocumentDidSave")
    nonisolated static let savedFileURLKey = "fileURL"

    /// The single editing gateway (SPEC §11.3): the store owns the model
    /// and every mutation goes through it as a `MapCommand` with an
    /// inverse registered on the undo manager.
    private(set) var store: MapStore

    /// The current model, owned by the store.
    var model: MapModel { store.model }

    /// The document's append-only review history (SPEC §8.1, F-STD-3):
    /// loaded from `study/reviews.jsonl` on open (tolerant of a
    /// truncated tail), appended on every grade, written on every save.
    /// Reviews are history, not edits — grading is deliberately not on
    /// the user's undo stack (ADR-0015).
    private(set) var reviewLog: [ReviewLog] = []

    /// F-TSK-4: the Reminders sync bookkeeping (`sync/reminders.json`
    /// inside the package, ADR-0048). It holds the chosen list, the
    /// Inbox node, per-node sync timestamps and tombstones — document
    /// metadata, not the model, so `map.json` and its schema are
    /// untouched. Changing it marks the document edited so autosave
    /// persists it.
    private var remindersSyncStateStorage: RemindersSyncState?

    var remindersSyncState: RemindersSyncState? {
        get { remindersSyncStateStorage }
        set {
            guard newValue != remindersSyncStateStorage else { return }
            remindersSyncStateStorage = newValue
            updateChangeCount(.changeDone)
        }
    }

    /// The document's Reminders coordinator (F-TSK-4). Created lazily:
    /// a document that never opts in never touches EventKit. Reads
    /// `remindersBackendOverride` at first access (the test seam).
    lazy var remindersSync = RemindersSyncCoordinator(
        document: self, backend: remindersBackendOverride)

    /// The EventKit backend the document's coordinator uses; nil means the
    /// real `EventKitReminderStore`. Tests set it before the first access
    /// to the coordinator, so the whole lifecycle runs against a fake.
    var remindersBackendOverride: ReminderStore?

    /// The FSRS scheduler at the document's desired retention
    /// (`studySettings`, default 0.9 per F-STD-3).
    var studyScheduler: FSRSScheduler {
        FSRSScheduler(options: .init(studySettings: store.model.studySettings))
    }

    nonisolated(unsafe) private(set) var meta: PackageMeta?
    nonisolated(unsafe) private var packageWrapper: FileWrapper?

    override init() {
        let manager = UndoManager()
        store = MapStore(model: Self.initialModel(), undoManager: manager)
        super.init()
        // The store's manager must be the document's, so Edit ▸ Undo and
        // NSDocument's own change-count integration see the same stacks.
        undoManager = manager
        meta = PackageMeta(appVersion: AppIdentity.appVersion, docID: store.model.docID)
    }

    /// A brand-new document opens with the user's default theme
    /// (F-STY-6, a `UserDefaults` preference; "paper" until they pick).
    /// Untitled-empty seeding happens in the window controller, so the
    /// document stays pristine until the first edit.
    static func initialModel() -> MapModel {
        var model = MapModel.emptyDocument()
        // F-STY-6: new documents start in the Settings ▸ General
        // default theme; Paper stays implicit (no stored selection).
        let themeID = ThemeCatalog.defaultThemeID
        if themeID != BuiltInThemes.defaultID {
            model.theme = ThemeSelection(id: themeID)
        }
        return model
    }

    /// Foreign formats (`.opml`, `.md`, `.txt`, `.mm`, `.xmind`,
    /// `.mindnode`) dispatched here by the declared document types
    /// (double-click, Dock drop, open/Import panel) import as a NEW
    /// untitled Arbor document: the model is imported, the source file's
    /// URL is dropped, and saving asks for a fresh `.arbor` location —
    /// the source file is never overwritten. The native package keeps
    /// the wrapper-based read below.
    override func read(from url: URL, ofType typeName: String) throws {
        if typeName != AppIdentity.documentUTI,
            let format = DocumentFormats.format(forExtension: url.pathExtension)
                ?? DocumentFormats.format(forUTType: typeName),
            format.canImport, format.id != DocumentFormats.arbor.id
        {
            let model = try DocumentImporter.importModel(at: url)
            MainActor.assumeIsolated {
                adoptImportedModel(model)
                // A foreign import is an untitled document in editing
                // state, not a "read" of the source file: drop the URL,
                // restore the native type, and mark edited. The name set
                // by AppKit from the source file is ignored until the
                // first real save gives the document one of its own.
                fileURL = nil
                fileType = AppIdentity.documentUTI
                importedUntitled = true
                updateChangeCount(.changeDone)
            }
            return
        }
        try super.read(from: url, ofType: typeName)
    }

    /// Set for documents that came in through a foreign-format import
    /// (read override or Import panel): F-EDT-14's root-derived name
    /// shows until the first save.
    var importedUntitled = false

    /// Adopts an imported (foreign-format) model: replaces the store,
    /// refreshes the package meta to the imported document's id, and
    /// leaves the document untitled and edited (SPEC §5.17: imports
    /// become a new Arbor document). A foreign file carries no Arbor
    /// theme, so the import keeps the untitled document's default
    /// theme (F-STY-6) instead of silently rendering as the engine's
    /// Paper fallback (ADR-0037).
    func adoptImportedModel(_ imported: MapModel) {
        var model = imported
        if model.theme == nil {
            model.theme = store.model.theme
        }
        store.replaceModel(model)
        meta = PackageMeta(appVersion: AppIdentity.appVersion, docID: model.docID)
        packageWrapper = nil
    }

    override func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
        // F-DOC-4: a package written by a NEWER app version has no
        // forward migration, but it still opens — read-only, with a
        // banner — instead of failing. JSON decoding ignores future
        // schema keys, so the current view of the model degrades
        // gracefully; the store's read-only gate (ADR-0023) makes the
        // enforcement real.
        let contents: PackageContents
        let newerFormat: Bool
        do {
            contents = try ArborPackage.read(from: fileWrapper)
            newerFormat = false
        } catch ArborError.unsupportedFormatVersion(let found, let expected) {
            contents = try ArborPackage.readWithoutMigration(from: fileWrapper)
            newerFormat = true
            packageLog.warning(
                "Package format \(found) is newer than this app's \(expected); opening read-only.")
        }
        var loaded = contents.model
        var repairedSomething = false
        if !contents.validationErrors.isEmpty {
            let repaired = MapRepairer.repair(contents.model)
            loaded = repaired.model
            for action in repaired.applied {
                packageLog.warning("Repaired package: \(String(describing: action))")
            }
            for error in repaired.remaining {
                packageLog.warning("Unrepaired violation: \(String(describing: error))")
            }
            repairedSomething = !repaired.applied.isEmpty
        }
        // A duplicated package (File ▸ Duplicate, Library ▸ Duplicate,
        // Save As of a still-open map) carries the original's docID and
        // reminder links. Two live documents driving one reminder would
        // rewrite each other forever, and re-identifying this file would
        // silently break the original's cross-document links (#62) and
        // Library backlinks. So nothing is rewritten on open: a copy that
        // would sync is suspended, and its window offers "Make
        // Independent Copy" (ADR-0048).
        let sidecar = RemindersSyncCodec.decode(contents.remindersSyncData)
        meta = contents.meta
        packageWrapper = fileWrapper
        // AppKit reads documents on the main thread (concurrent document
        // reading is off), so the hand-off to the main-actor store is safe.
        MainActor.assumeIsolated {
            isRemindersCopySuspended =
                sidecar?.enabled == true
                && Self.hasLiveDocument(withDocID: loaded.docID, otherThan: self)
            // The review log rides in the package (SPEC §8.1); a truncated
            // tail is the log's normal interrupted-append failure and is
            // tolerated by the codec.
            reviewLog = Self.decodeReviewLog(contents.studyLogData)
            // F-TSK-4: the Reminders sidecar rides in the package; a
            // missing or unreadable one reads as "never opted in".
            remindersSyncStateStorage = sidecar
            isReadOnlyFormat = newerFormat
            store.replaceModel(loaded)
            store.isReadOnly = newerFormat
            if repairedSomething {
                updateChangeCount(.changeDone)
            }
        }
    }

    /// True when this package's docID is already owned by another open
    /// document — a copy of a live map. Reminders sync is paused for this
    /// document until the user makes it independent; the docID itself is
    /// never changed behind their back (ADR-0048).
    private(set) var isRemindersCopySuspended = false

    /// True when another open document already owns `docID` — the signal
    /// that this package is a copy of that live document. `+Copies` keeps
    /// it outside the class body so the type stays within the lint budget.

    /// True when the document came from a newer app version's package
    /// (F-DOC-4): the store is read-only and the window shows a banner.
    /// Set by the read override above; never mutated afterwards.
    private(set) var isReadOnlyFormat = false

    /// The banner text a read-only document's windows carry.
    var readOnlyBannerText: String? {
        isReadOnlyFormat
            ? "Read-Only — this document was saved by a newer version of Arbor." : nil
    }

    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        // F-DOC-2: an inline note editor holds its live text in a
        // session until focus loss. Commit every open surface BEFORE the
        // model is read, so a save or autosave never writes a note that
        // is one keystroke behind.
        flushOpenNoteEditors()
        let model = store.model
        // Every save (autosave included) ends the open typing session, so
        // further typing on the same node closes a fresh undo group and
        // re-dirties the document. This is also an undo-step boundary for
        // a note session: NSDocument's change-count tracking only
        // advances when a new undo group closes, and a group cannot span
        // a save without making an undo-to-saved-state look dirty again
        // (ADR-0045).
        store.closeEditSession()
        let current = meta ?? PackageMeta(appVersion: AppIdentity.appVersion, docID: model.docID)
        let updated = PackageMeta(
            formatVersion: current.formatVersion,
            appVersion: AppIdentity.appVersion,
            created: current.created,
            modified: Date(),
            docID: model.docID,
            // F-AI-5: who made the most recent change — .ai for AI
            // mutations (the store stamps it), surfaced in the package
            // metadata as lastModifiedBy.
            lastModifiedBy: store.lastAuthor
        )
        let root: FileWrapper
        if let packageWrapper {
            root = packageWrapper
        } else {
            root = try ArborPackage.makeFileWrapper(model: model, meta: updated)
        }
        try ArborPackage.updateFileWrapper(root, model: model, meta: updated)
        // F-INT-3: real saves refresh the Quick Look previews. Autosaves
        // skip them on purpose — the SPEC §11.8 autosave budget is 2 ms
        // on the main thread and a render cannot fit there; the previews
        // refresh on the next explicit save.
        if !isAutosavingSave {
            DocumentQuickLook.attachPreviews(to: root, model: model, variant: quickLookVariant)
        }
        if !reviewLog.isEmpty, let encoded = try? ReviewLogCodec.encode(reviewLog) {
            ArborPackage.setStudyLog(Data(encoded.utf8), in: root)
        }
        // F-TSK-4: the Reminders sidecar (ADR-0048). Absent until the
        // user opts a document in, so non-syncing packages are unchanged.
        if let encoded = RemindersSyncCodec.encode(remindersSyncState) {
            ArborPackage.setRemindersSyncData(encoded, in: root)
        }
        packageWrapper = root
        meta = updated
        return root
    }

    /// The save operation AppKit is currently performing, recorded by
    /// the `writeSafely` override (NSDocument exposes no direct "is this
    /// an autosave" query).
    nonisolated(unsafe) private var currentSaveOperation: NSDocument.SaveOperationType?

    /// Commits every open note editor's pending text (sidebar, popover,
    /// floating windows) without ending its session. Called before each
    /// save/autosave and on application termination (F-DOC-2): no note
    /// text is ever dropped by a write or a quit, and the commit marks
    /// the document dirty so AppKit can prompt before exiting.
    func flushOpenNoteEditors() {
        for case let controller as DocumentWindowController in windowControllers {
            controller.flushNoteSurfaces()
        }
    }

    override func writeSafely(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType
    ) throws {
        currentSaveOperation = saveOperation
        defer { currentSaveOperation = nil }
        try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
        // F-LIB-3: the library coordinator reindexes this package.
        NotificationCenter.default.post(
            name: MapDocument.didSaveNotification,
            object: self,
            userInfo: [MapDocument.savedFileURLKey: url])
    }

    /// True while an autosave operation drives the current write.
    private var isAutosavingSave: Bool {
        guard let operation = currentSaveOperation else { return false }
        return operation == .autosaveInPlaceOperation || operation == .autosaveElsewhereOperation
            || operation == .autosaveAsOperation
    }

    /// The appearance Quick Look previews render in: the document's
    /// explicit override, else the frontmost window's effective
    /// appearance, else light.
    private var quickLookVariant: ThemeVariant {
        switch model.appearance {
        case .dark: return .dark
        case .light: return .light
        case .auto, .none:
            for case let controller as DocumentWindowController in windowControllers {
                return controller.canvas.effectiveVariant
            }
            return .light
        }
    }

    override static var autosavesInPlace: Bool { true }

    /// False inside the hosted test runner. Tests leave documents dirty
    /// and remove their temp folders. A timed autosave that fires late
    /// then fails and AppKit shows its error as a modal alert. That modal
    /// blocks the test host from exiting (CI hung for hours after the
    /// tests had passed). Explicit `autosave(withImplicitCancellability:)`
    /// calls still run.
    nonisolated static let schedulesAutosaving = !isTestHost
    /// Running inside the hosted XCTest runner.
    nonisolated static let isTestHost = NSClassFromString("XCTestCase") != nil

    override func scheduleAutosaving() {
        guard Self.schedulesAutosaving else { return }
        super.scheduleAutosaving()
    }

    /// The native package plus every importable foreign format (F-IO):
    /// the open panel offers them, and the `read(from:ofType:)` override
    /// imports them as new untitled documents.
    override static var readableTypes: [String] {
        [AppIdentity.documentUTI]
            + DocumentImporter.importableFormats.map(\.utTypeIdentifier)
    }

    override static var writableTypes: [String] { [AppIdentity.documentUTI] }

    // MARK: auto-naming (F-EDT-14)

    /// Untitled documents take their display name from the root's text:
    /// first line, path-illegal characters replaced, falling back to
    /// "Untitled" (NSDocument's own default). An explicit document title
    /// (SPEC §8.2) wins. Once renamed or saved, the stored name stands.
    private var storedDisplayName: String?

    override var displayName: String? {
        get {
            // A foreign import is untitled: its name derives from the
            // root until the first save (which gives fileURL a value and
            // falls through to the normal rules).
            if importedUntitled, fileURL == nil {
                return Self.derivedName(for: store.model) ?? "Untitled"
            }
            if let storedDisplayName { return storedDisplayName }
            guard fileURL == nil else { return super.displayName }
            return Self.derivedName(for: store.model) ?? super.displayName
        }
        set {
            // A rename (title bar) or the first save assigns the name
            // AppKit chose; remember it so the derived name yields.
            storedDisplayName = newValue
            for case let controller as DocumentWindowController in windowControllers {
                controller.window?.title = newValue ?? ""
            }
        }
    }

    /// The save panel's default file name on the first save of an
    /// untitled document is the auto-derived name (F-EDT-14).
    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        let accepted = super.prepareSavePanel(savePanel)
        if fileURL == nil, let name = Self.derivedName(for: store.model) {
            savePanel.nameFieldStringValue = name
        }
        return accepted
    }

    /// The name an untitled document shows and saves under, or nil when
    /// the root has no usable text (then NSDocument's "Untitled" stands).
    static func derivedName(for model: MapModel) -> String? {
        if let explicit = model.title?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return sanitizedDocumentName(from: explicit)
        }
        guard let rootID = model.roots.first, let root = model.nodes[rootID] else { return nil }
        return sanitizedDocumentName(from: root.title.text)
    }

    /// Filename-safe form of the root text: first line only, path
    /// separators and colons become "-", control characters dropped,
    /// ends stripped of dots and whitespace, capped at 80 characters.
    static func sanitizedDocumentName(from raw: String) -> String? {
        let firstLine =
            raw.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).first.map(
                String.init) ?? ""
        var name = ""
        for scalar in firstLine.unicodeScalars {
            guard !CharacterSet.controlCharacters.contains(scalar) else { continue }
            if "/:\\".unicodeScalars.contains(scalar) {
                name.unicodeScalars.append("-")
                continue
            }
            name.unicodeScalars.append(scalar)
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !name.isEmpty else { return nil }
        return String(name.prefix(80))
    }

    override func makeWindowControllers() {
        let controller = DocumentWindowController(document: self)
        addWindowController(controller)
        // F-REL-5: a cross-map link is resolved through the library
        // index, opened, then its node selected — assigned once here so
        // no window ever carries the dead seam.
        controller.onOpenExternalDocument = { [weak controller] docID, nodeID in
            ExternalLinkRouter.shared.open(
                docID: docID, nodeID: nodeID, from: controller?.window)
        }
        store.onChange = { [weak self] origin in
            self?.storeDidChange(origin)
        }
        remindersSync.start()
    }

    // MARK: printing (F-INT-9)

    /// File ▸ Print… (⌘P, the macOS standard — the Quick Open conflict
    /// was settled in ADR-0013: Quick Open ⇧⌘O, Command Palette ⇧⌘P).
    /// Presents the Print panel with the Arbor options accessory; the
    /// job itself is composed and printed in `MapDocument+Print.swift`.
    override func printDocument(_ sender: Any?) {
        presentPrintPanel()
    }

    /// A store change rebuilds the visible scene — incrementally when the
    /// change set is small (SPEC §11.3), a full rebuild otherwise. The
    /// change count is left to NSDocument's undo-manager integration (each
    /// closed undo group is a change, each undo/redo moves it
    /// back/forward); counting performs here as well would leave a
    /// document undone back to its saved state still marked edited.
    private func storeDidChange(_ origin: MapStore.ChangeOrigin) {
        if case .nonUndoable = origin {
            // A grading write registered no undo group, so the undo
            // integration can't see it — mark the document dirty here so
            // the next autosave persists the FSRS state and the log
            // (ADR-0015).
            updateChangeCount(.changeDone)
        }
        // Only an explicit delete command mirrors into Reminders; undo,
        // redo, a revert and an import undo never do (ADR-0048).
        if case .perform(let command) = origin {
            remindersSync.recordUserDelete(command)
        }
        for case let controller as DocumentWindowController in windowControllers {
            controller.modelDidChange(origin: origin)
        }
        // F-TSK-4: task edits trigger a debounced Reminders pass.
        remindersSync.modelDidChange()
    }

    // MARK: study grading (F-STD-3, ADR-0015)

    /// Grades one card now: the node's stored FSRS state advances
    /// through the store's NON-undoable write path (the review log
    /// entry this produces can never be undone, so the state must not
    /// carry an undo step either), and the review is appended to the
    /// document's log. Returns the scheduled next card, or nil when the
    /// card's node vanished or the write failed.
    @discardableResult
    func grade(card: MapStudy.Card, grade: Grade, now: Date = Date()) -> FSRSCard? {
        guard let node = store.model.nodes[card.nodeID] else { return nil }
        let current = StudyStates.cardState(for: card, in: node.study, now: now)
        let review = studyScheduler.review(current, at: now, grade: grade)
        let study = StudyStates.writing(review.card.persisted(), for: card, in: node.study)
        do {
            try store.performWithoutUndo(.setStudy(name: "Grade Card", id: card.nodeID, study: study))
        } catch {
            return nil
        }
        reviewLog.append(review.record(cardID: card.id))
        return review.card
    }

    /// Decodes the package's raw review log bytes; anything undecodable
    /// reads as an empty history (the log is disposable comfort data —
    /// F-STD-3's state lives on the nodes).
    private static func decodeReviewLog(_ data: Data?) -> [ReviewLog] {
        guard let data, let text = String(data: data, encoding: .utf8) else { return [] }
        return (try? ReviewLogCodec.decode(text)) ?? []
    }

    // MARK: assets (SPEC §8.1, F-CNT-2/7)

    /// Stores `data` content-addressed in the package's `assets/` and
    /// returns the filename (`<sha256>.<ext>`). The bytes live in the
    /// package wrapper immediately, so an autosave or a save writes
    /// them even before the referencing command lands. Idempotent for
    /// identical bytes.
    func addAsset(_ data: Data, ext: String) -> String {
        if packageWrapper == nil {
            // An unsaved document: give it a package skeleton so the
            // asset has somewhere to live before the first save.
            packageWrapper = FileWrapper(directoryWithFileWrappers: [:])
        }
        guard let root = packageWrapper else { return "" }
        return ArborPackage.addAsset(data, ext: ext, in: root)
    }

    /// One asset's bytes by filename (an in-memory wrapper hit), or
    /// nil when the package has no such entry. Main-actor by
    /// construction — the off-main decode takes the returned bytes.
    func assetData(_ name: String) -> Data? {
        guard let root = packageWrapper else { return nil }
        return ArborPackage.assetData(name, in: root)
    }

    /// Extracts `attachment` to a cache directory for Quick Look
    /// (F-CNT-7) and returns the URL; nil when the asset is missing.
    /// The directory is per-docID, refreshed on each open so stale
    /// extractions never shadow the package.
    func extractedAssetURL(_ attachment: Attachment) -> URL? {
        guard let data = assetData(attachment.asset) else { return nil }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ArborAttachments/\(store.model.docID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let url = base.appendingPathComponent(attachment.name)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return nil
        }
        return url
    }

    // MARK: external modification (F-DOC-3)

    /// NSFilePresenter (NSDocument already conforms): the document's
    /// file changed under us — iCloud, Dropbox, another copy of Arbor.
    /// Our own coordinated saves bump `fileModificationDate` in lock
    /// step, so an equal date is our own write and ignored. A real
    /// external change reloads automatically when there are no local
    /// edits; with unsaved edits it offers Reload through a sheet (the
    /// document is only ever reverted with the user's consent, and
    /// headless — no window — keeps the edits untouched).
    ///
    /// The presenter contract is nonisolated, but AppKit delivers
    /// NSDocument's presenter callbacks on the main thread (concurrent
    /// document reading is off and the presenter is registered there),
    /// so the main-actor hop below is an assumption the app already
    /// makes in `read(from:ofType:)`.
    override nonisolated func presentedItemDidChange() {
        guard let url = fileURL, let known = fileModificationDate else { return }
        guard
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let modified = attributes[.modificationDate] as? Date, modified != known
        else { return }
        MainActor.assumeIsolated {
            if isDocumentEdited {
                offerReloadSheet(url: url)
            } else {
                reloadFromDisk(url)
            }
        }
    }

    /// The F-DOC-3 offer: Reload (default) or Keep Mine. Never shown
    /// headless, and never twice (one sheet per window).
    private func offerReloadSheet(url: URL) {
        guard let window = windowForSheet, window.attachedSheet == nil else { return }
        let documentName = displayName ?? "this document"
        let alert = NSAlert()
        alert.messageText = "The document was changed on disk."
        alert.informativeText =
            "Another application modified \"\(documentName)\". Reload it and discard your local edits?"
        alert.addButton(withTitle: "Reload")
        alert.addButton(withTitle: "Keep Mine")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn {
                self?.reloadFromDisk(url)
            }
        }
    }

    /// Re-reads the package at `url` through the normal read path and
    /// refreshes every window's scene. A read-only document (F-DOC-4)
    /// stays read-only; a revert of one is the one sanctioned reload.
    private func reloadFromDisk(_ url: URL) {
        do {
            try revert(toContentsOf: url, ofType: fileType ?? AppIdentity.documentUTI)
            for case let controller as DocumentWindowController in windowControllers {
                controller.refreshAfterRevert()
            }
        } catch {
            packageLog.warning("Reload after external change failed: \(String(describing: error))")
        }
    }
}

private let packageLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "arbor", category: "document")

// MARK: copied packages (F-TSK-4, ADR-0048)

extension MapDocument {
    /// True when another open document already owns `docID` — the signal
    /// that this package is a copy of that live document. Document ids
    /// are compared case-insensitively, like every other ownership check
    /// (ADR-0048).
    static func hasLiveDocument(
        withDocID docID: String, otherThan document: MapDocument
    ) -> Bool {
        NSDocumentController.shared.documents.contains { other in
            guard let map = other as? MapDocument, map !== document else { return false }
            return map.model.docID.caseInsensitiveCompare(docID) == .orderedSame
        }
    }

    /// The banner text a paused copy's windows carry.
    var remindersCopyBannerText: String? {
        isRemindersCopySuspended ? RemindersSyncStatus.copySuspensionText : nil
    }

    /// Gives a copied package its own identity: a fresh docID, no
    /// `task.reminderID` links and a detached (sync-off) sidecar. This is
    /// an explicit, explained action — the banner's button confirms it,
    /// then the change is marked edited so the next save persists it
    /// (ADR-0048). Library ▸ Duplicate does the same to the copy on disk.
    func makeIndependentCopy() {
        guard isRemindersCopySuspended else { return }
        let independent = RemindersSyncCopy.detachedModel(store.model)
        store.replaceModel(independent)
        remindersSyncStateStorage = RemindersSyncCopy.detachedState(remindersSyncStateStorage)
        if let current = meta {
            meta = PackageMeta(
                formatVersion: current.formatVersion,
                appVersion: AppIdentity.appVersion,
                created: current.created,
                modified: Date(),
                docID: independent.docID,
                lastModifiedBy: current.lastModifiedBy)
        }
        isRemindersCopySuspended = false
        updateChangeCount(.changeDone)
        for case let controller as DocumentWindowController in windowControllers {
            controller.remindersCopyDidResolve()
        }
        remindersSync.resumeAfterCopyResolved()
    }
}
