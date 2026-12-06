import AppKit
import Foundation
import MapCore
import Testing

@testable import Arbor

@MainActor
struct MapDocumentTests {
    @Test func untitledDocumentThroughController() throws {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI)
                as? MapDocument)
        #expect(document.fileURL == nil)
        #expect(document.model.nodes.isEmpty)
        #expect(document.model.roots.isEmpty)
        #expect(document.meta?.formatVersion == ArborFormat.formatVersion)
        #expect(document.meta?.docID == document.model.docID)
    }

    @Test func openSaveRoundTripsThroughDocumentController() throws {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI)
                as? MapDocument)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("m0-\(UUID().uuidString).arbor")
        defer { try? FileManager.default.removeItem(at: url) }

        try document.write(to: url, ofType: AppIdentity.documentUTI)

        let reopened = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: url, ofType: AppIdentity.documentUTI) as? MapDocument)
        #expect(reopened.fileURL == url)
        #expect(reopened.fileType == AppIdentity.documentUTI)
        #expect(reopened.fileModificationDate != nil)
        #expect(reopened.model == document.model)
        #expect(reopened.meta?.docID == document.meta?.docID)
    }

    @Test func assetsAndReviewLogSurviveSaves() throws {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI)
                as? MapDocument)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("m0-\(UUID().uuidString).arbor")
        defer { try? FileManager.default.removeItem(at: url) }

        try document.write(to: url, ofType: AppIdentity.documentUTI)

        try Data("asset-bytes".utf8)
            .write(to: url.appendingPathComponent("assets/hello.txt"))
        try Data("{\"card\":\"c1\"}\n".utf8)
            .write(to: url.appendingPathComponent("study/reviews.jsonl"))

        let opened = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: url, ofType: AppIdentity.documentUTI) as? MapDocument)
        try opened.writeSafely(to: url, ofType: AppIdentity.documentUTI, for: .saveOperation)
        try opened.writeSafely(to: url, ofType: AppIdentity.documentUTI, for: .saveOperation)

        let assetPath = url.appendingPathComponent("assets/hello.txt").path
        let reviewsPath = url.appendingPathComponent("study/reviews.jsonl").path
        #expect(FileManager.default.contents(atPath: assetPath) == Data("asset-bytes".utf8))
        #expect(
            FileManager.default.contents(atPath: reviewsPath) == Data("{\"card\":\"c1\"}\n".utf8))

        let reopened = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: url, ofType: AppIdentity.documentUTI) as? MapDocument)
        #expect(reopened.model == opened.model)
    }

    @Test func documentWithValidationViolationStillOpens() throws {
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000.25)
        var model = MapModel.emptyDocument()
        let rootID = UUID().uuidString
        model.roots = [rootID]
        model.nodes[rootID] = Node(
            id: rootID, title: NodeTitle(text: "Root"), created: timestamp, modified: timestamp)
        model.nodes[rootID]?.tags = ["ghost-tag"]

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("m0-\(UUID().uuidString).arbor")
        defer { try? FileManager.default.removeItem(at: url) }
        try ArborPackage.write(model, meta: PackageMeta(docID: model.docID), to: url)

        let opened = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: url, ofType: AppIdentity.documentUTI) as? MapDocument)
        #expect(opened.fileURL == url)
        #expect(opened.model.nodes.count == model.nodes.count)
        #expect(opened.model.nodes[rootID]?.tags?.isEmpty == true)
        #expect(opened.model.nodes[rootID]?.title.text == "Root")
    }

    /// NSDocument posts its undo-group change counts on a later run-loop
    /// turn; spin briefly so `isDocumentEdited` reflects them.
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    /// An untitled document whose store groups are the top-level undo
    /// groups. In the app each key event closes the undo manager's
    /// by-event group; a test runs inside one long run-loop pass, where
    /// that outer group would never close.
    private func makeEditableDocument() throws -> MapDocument {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI)
                as? MapDocument)
        document.undoManager?.groupsByEvent = false
        return document
    }

    @Test func undoingBackToTheSavedStateClearsTheEditedFlag() throws {
        let document = try makeEditableDocument()
        try document.store.perform(.addRoot(index: nil, node: Node(id: UUID().uuidString)))
        settle()
        #expect(document.isDocumentEdited)

        document.undoManager?.undo()
        settle()
        #expect(!document.isDocumentEdited)
    }

    @Test func typingAfterASaveDirtiesTheDocumentAgain() throws {
        let document = try makeEditableDocument()
        let id = UUID().uuidString
        try document.store.perform(.addRoot(index: nil, node: Node(id: id)))
        try document.store.perform(.editText(id: id, title: NodeTitle(text: "A")))
        settle()
        _ = try document.fileWrapper(ofType: AppIdentity.documentUTI)
        document.updateChangeCount(.changeCleared)
        #expect(!document.isDocumentEdited)

        try document.store.perform(.editText(id: id, title: NodeTitle(text: "AB")))
        settle()
        #expect(document.isDocumentEdited)
    }

    /// The hosted test runner never schedules timed autosaves, so a late
    /// autosave error can't leave a modal alert blocking the host's exit.
    @Test func testHostDoesNotScheduleAutosaves() {
        #expect(!MapDocument.schedulesAutosaving)
    }

    // MARK: copies of a live map (ADR-0048)

    /// Writes a package with one linked task, and (when `enabled`) an
    /// opted-in Reminders sidecar.
    private func writePackage(at url: URL, docID: String, syncEnabled: Bool) throws {
        var model = MapModel.emptyDocument(docID: docID)
        var node = Node(id: "ROOT", title: NodeTitle(text: "Ship"))
        node.task = NodeTask(reminderID: "R1")
        model.nodes["ROOT"] = node
        model.roots = ["ROOT"]
        try ArborPackage.write(model, meta: PackageMeta(docID: docID), to: url)
        guard syncEnabled else { return }
        let wrapper = try FileWrapper(url: url, options: [])
        let sidecar = RemindersSyncState(
            enabled: true, listIdentifier: "L1", listTitle: "Work",
            nodes: [
                "ROOT": ReminderNodeRecord(
                    reminderID: "R1", lastSyncedAt: Date(), lastReminderModified: Date(),
                    detached: false)
            ])
        ArborPackage.setRemindersSyncData(RemindersSyncCodec.encode(sidecar), in: wrapper)
        try wrapper.write(to: url, options: .atomic, originalContentsURL: url)
    }

    private func makeCopy(of originalURL: URL, named name: String) throws -> URL {
        let copyURL = originalURL.deletingLastPathComponent().appending(path: name)
        try FileManager.default.copyItem(at: originalURL, to: copyURL)
        return copyURL
    }

    /// Opening a second live copy of a synced map used to mint a new docID
    /// behind the user's back, breaking cross-document links (#62) and
    /// Library backlinks. It now keeps its identity, pauses sync and
    /// offers one explicit action.
    @Test func aCopiedSyncedMapPausesInsteadOfLosingItsIdentity() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "arbor-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let originalURL = directory.appending(path: "Original.arbor")
        try writePackage(at: originalURL, docID: "COPYDOC", syncEnabled: true)
        let copyURL = try makeCopy(of: originalURL, named: "Copy.arbor")

        let original = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: originalURL, ofType: AppIdentity.documentUTI) as? MapDocument)
        // NSDocumentController's makeDocument does not register the
        // document; the copy's open must see the original as live.
        NSDocumentController.shared.addDocument(original)
        defer { NSDocumentController.shared.removeDocument(original) }
        #expect(!original.isRemindersCopySuspended)

        let copy = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: copyURL, ofType: AppIdentity.documentUTI) as? MapDocument)
        NSDocumentController.shared.addDocument(copy)
        defer { NSDocumentController.shared.removeDocument(copy) }
        #expect(copy.model.docID == "COPYDOC", "the copy keeps its identity on open")
        #expect(copy.isRemindersCopySuspended)
        #expect(copy.remindersCopyBannerText == RemindersSyncStatus.copySuspensionText)
        #expect(copy.model.nodes["ROOT"]?.task?.reminderID == "R1", "nothing is stripped on open")
        #expect(copy.remindersSyncState?.enabled == true, "the sidecar is untouched on open")

        copy.makeIndependentCopy()
        #expect(copy.model.docID != "COPYDOC", "now it has its own identity")
        #expect(copy.model.nodes["ROOT"]?.task?.reminderID == nil)
        #expect(copy.remindersSyncState?.enabled != true, "and sync stays off until re-opted in")
        #expect(!copy.isRemindersCopySuspended)
        #expect(copy.remindersCopyBannerText == nil)
    }

    /// A copied package that never synced is left completely alone: no
    /// identity rewrite, no banner, no sidecar change.
    @Test func aCopiedUnsyncedMapKeepsItsIdentityQuietly() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "arbor-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let originalURL = directory.appending(path: "Original.arbor")
        try writePackage(at: originalURL, docID: "PLAINDOC", syncEnabled: false)
        let copyURL = try makeCopy(of: originalURL, named: "Copy.arbor")

        let original = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: originalURL, ofType: AppIdentity.documentUTI) as? MapDocument)
        NSDocumentController.shared.addDocument(original)
        defer { NSDocumentController.shared.removeDocument(original) }
        let copy = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: copyURL, ofType: AppIdentity.documentUTI) as? MapDocument)
        NSDocumentController.shared.addDocument(copy)
        defer { NSDocumentController.shared.removeDocument(copy) }

        #expect(original.model.docID == "PLAINDOC")
        #expect(copy.model.docID == "PLAINDOC", "never rewritten")
        #expect(!copy.isRemindersCopySuspended)
        #expect(copy.remindersCopyBannerText == nil)
        #expect(copy.model.nodes["ROOT"]?.task?.reminderID == "R1")
    }
}
