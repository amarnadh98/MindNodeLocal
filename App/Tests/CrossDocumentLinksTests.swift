import AppKit
import Foundation
import MapCore
import MapLibrary
import Testing

@testable import Arbor

/// Hosted tests for F-REL-5's cross-map links: the router resolves an
/// indexed docID to its package (found) and reports a dead link instead
/// of silence (not found), a document window always gets the router
/// seam assigned, and the "Linked From" list is fed by the library
/// index's existing backlinks query.
@MainActor
struct CrossDocumentLinksTests {
    // MARK: fixtures

    /// A throwaway library (index/bookmarks/templates) plus a package
    /// folder, so nothing touches the user's real library.
    private struct TestLibrary {
        let coordinator: LibraryCoordinator
        let root: URL
        let cleanup: () -> Void
    }

    private func makeLibrary() throws -> TestLibrary {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cross-links-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let coordinator = LibraryCoordinator(
            indexURL: root.appendingPathComponent("Index.sqlite"),
            bookmarkStore: AppBookmarkStore(baseURL: root.appendingPathComponent("Bookmarks")),
            templateStore: TemplateStore(directory: root.appendingPathComponent("Templates"))
        )
        return TestLibrary(
            coordinator: coordinator, root: root,
            cleanup: { try? FileManager.default.removeItem(at: root) })
    }

    /// Writes a two-node package into `root`: a "Source" root with one
    /// child, optionally carrying an `x-arbor` link to another node.
    private func writePackage(
        in root: URL, docID: String, linkTo target: (docID: String, nodeID: String)? = nil
    ) throws -> URL {
        var model = MapModel(docID: docID)
        let rootID = "root-\(docID)"
        model.nodes[rootID] = Node(id: rootID, title: NodeTitle(text: "Source"))
        model.roots = [rootID]
        let childID = "child-\(docID)"
        model.nodes[childID] = Node(id: childID, parent: rootID, title: NodeTitle(text: "Pointing"))
        model.nodes[rootID]?.children = [childID]
        if let target {
            model.nodes[childID]?.link = MapLibrary.ArborLink.url(
                docID: target.docID, nodeID: target.nodeID)
        }
        let url = root.appendingPathComponent("map-\(docID).arbor")
        try ArborPackage.write(model, meta: PackageMeta(docID: docID), to: url)
        return url
    }

    // MARK: router

    @Test func routerResolvesAnIndexedDocIDAndSelectsItsNode() async throws {
        let library = try makeLibrary()
        defer { library.cleanup() }
        let coordinator = library.coordinator
        let root = library.root
        let docID = "target-\(UUID().uuidString)"
        let package = try writePackage(in: root, docID: docID)
        try await coordinator.service.database.indexPackage(at: package)

        let router = ExternalLinkRouter()
        router.library = coordinator
        var opened: [(ExternalLinkRouter.Target, String?)] = []
        router.opener = { target, node in opened.append((target, node)) }
        var reportedMissing: [String] = []
        router.presentNotFound = { reference, _ in reportedMissing.append(reference) }

        await router.performOpen(docID: docID, nodeID: "node-a", window: nil)

        let openedTarget = try #require(opened.first)
        #expect(opened.count == 1)
        #expect(openedTarget.0.docID == docID)
        #expect(openedTarget.0.path == package.resolvingSymlinksInPath().path)
        #expect(openedTarget.1 == "node-a")
        #expect(reportedMissing.isEmpty)
    }

    @Test func routerReportsALinkedMapThatDoesNotExist() async throws {
        let library = try makeLibrary()
        defer { library.cleanup() }
        let coordinator = library.coordinator

        let router = ExternalLinkRouter()
        router.library = coordinator
        var opened = 0
        router.opener = { _, _ in opened += 1 }
        var reportedMissing: [(String, NSWindow?)] = []
        router.presentNotFound = { reference, window in
            reportedMissing.append((reference, window))
        }

        await router.performOpen(
            docID: "missing-\(UUID().uuidString)", nodeID: "node-a", window: nil)

        #expect(opened == 0)
        #expect(reportedMissing.count == 1)
        #expect(reportedMissing.first?.0.contains("missing-") == true)
    }

    /// The window controllers MapDocument creates must carry the router
    /// assignment — the old code left `onOpenExternalDocument` nil
    /// forever, so every cross-document click was a silent no-op.
    @Test func documentWindowsGetTheExternalLinkSeamAssigned() throws {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI)
                as? MapDocument)
        defer { document.close() }
        document.makeWindowControllers()
        let controller = try #require(
            document.windowControllers.first as? DocumentWindowController)
        #expect(controller.onOpenExternalDocument != nil)
    }

    // MARK: backlinks (F-LIB-3 → F-REL-5)

    @Test func backlinksQueryFindsLinksIntoTheSelectedNode() async throws {
        let library = try makeLibrary()
        defer { library.cleanup() }
        let coordinator = library.coordinator
        let root = library.root
        let targetDocID = "target-\(UUID().uuidString)"
        let sourceDocID = "source-\(UUID().uuidString)"
        let targetPackage = try writePackage(in: root, docID: targetDocID)
        let sourcePackage = try writePackage(
            in: root, docID: sourceDocID,
            linkTo: (docID: targetDocID, nodeID: "child-\(targetDocID)"))
        try await coordinator.service.database.indexPackage(at: targetPackage)
        try await coordinator.service.database.indexPackage(at: sourcePackage)

        let links = await coordinator.indexedBacklinks(
            docID: targetDocID, nodeID: "child-\(targetDocID)")

        let link = try #require(links.first)
        #expect(links.count == 1)
        #expect(link.sourceDocID == sourceDocID)
        #expect(link.sourceNodeID == "child-\(sourceDocID)")
        #expect(link.sourceDocumentTitle == "Source")
        #expect(link.targetDocID == targetDocID.lowercased())
        #expect(link.targetNodeID == "child-\(targetDocID)".lowercased())
    }

    /// The popover's row model is the index row verbatim, with a
    /// document-title fallback when the source node has no text.
    @Test func linkedFromRowsMirrorIndexedBacklinks() async throws {
        let library = try makeLibrary()
        defer { library.cleanup() }
        let coordinator = library.coordinator
        let root = library.root
        let targetDocID = "target-\(UUID().uuidString)"
        let sourceDocID = "source-\(UUID().uuidString)"
        let targetPackage = try writePackage(in: root, docID: targetDocID)
        let sourcePackage = try writePackage(
            in: root, docID: sourceDocID,
            linkTo: (docID: targetDocID, nodeID: "child-\(targetDocID)"))
        try await coordinator.service.database.indexPackage(at: targetPackage)
        try await coordinator.service.database.indexPackage(at: sourcePackage)

        let links = await coordinator.indexedBacklinks(
            docID: targetDocID, nodeID: "child-\(targetDocID)")
        let entries = links.map(LinkedFromEntry.init)

        let entry = try #require(entries.first)
        #expect(entry.docID == sourceDocID)
        #expect(entry.nodeID == "child-\(sourceDocID)")
        #expect(entry.displayTitle == "Pointing")
        #expect(entry.accessibilityDescription == "Pointing, in Source")
        #expect(entry.path.hasSuffix("map-\(sourceDocID).arbor"))
    }

    // MARK: case-insensitive link ids

    /// A shown document whose model carries `docID` and a small chain of
    /// `nodeIDs` (first = root). Untitled, so nothing touches disk.
    private func makeShownDocument(
        docID: String, nodeIDs: [String], title: String? = nil
    ) throws -> (MapDocument, DocumentWindowController) {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI)
                as? MapDocument)
        var model = document.model
        model.docID = docID
        model.title = title
        model.nodes = [:]
        model.roots = []
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for (index, id) in nodeIDs.enumerated() {
            let parent = index == 0 ? nil : nodeIDs[0]
            model.nodes[id] = Node(
                id: id, parent: parent, title: NodeTitle(text: "node \(index)"),
                created: date, modified: date)
            if let parent {
                model.nodes[parent]?.children.append(id)
            } else {
                model.roots = [id]
            }
        }
        document.store.replaceModel(model)
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        let controller = try #require(
            document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        controller.canvas.commitEditing()
        return (document, controller)
    }

    /// The Concept Index writes lowercased doc/node ids
    /// (`MapLibrary.ArborLink.url`) while the target model's ids are
    /// upper-case UUID strings; the cross-map route must still select
    /// and center the node.
    @Test func crossMapLinkOpensAndSelectsALowercasedNodeID() throws {
        let targetDocID = UUID().uuidString
        let targetNodeID = "NODE-\(UUID().uuidString)"
        let (target, targetController) = try makeShownDocument(
            docID: targetDocID, nodeIDs: [targetNodeID])
        defer { target.close() }

        AutomationRouter.shared.openResolvedMap(
            at: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).arbor"),
            docID: targetDocID.lowercased(), node: targetNodeID.lowercased())

        #expect(targetController.canvas.selection == [targetNodeID])
    }

    /// The same-document guard compares the link's (lowercased) docID
    /// case-insensitively and resolves the node id to the model's own
    /// spelling before selecting it.
    @Test func sameDocumentLinkSelectsALowercasedNodeID() throws {
        let docID = UUID().uuidString
        let rootID = "ROOT-\(UUID().uuidString)"
        let nodeID = "NODE-\(UUID().uuidString)"
        let (document, controller) = try makeShownDocument(
            docID: docID, nodeIDs: [rootID, nodeID])
        defer { document.close() }

        let link = MapLibrary.ArborLink.url(docID: docID, nodeID: nodeID)
        try document.store.perform(.setLink(id: rootID, link: link))

        controller.openLink(id: rootID)

        #expect(controller.canvas.selection == [nodeID])
    }

    /// Link resolution matches docIDs only: a stale id that happens to
    /// be an open map's display title must not resolve to that map.
    @Test func linkResolutionNeverMatchesByDisplayTitle() async throws {
        let staleID = "STALE-\(UUID().uuidString)"
        let (document, _) = try makeShownDocument(
            docID: UUID().uuidString, nodeIDs: ["ROOT-\(UUID().uuidString)"], title: staleID)
        defer { document.close() }
        #expect(document.displayName == staleID)

        let resolved = await ExternalLinkRouter().resolve(docID: staleID)

        #expect(resolved == nil)
    }

    /// The open-document arm still resolves a lowercased docID (links
    /// lowercase it) without falling back to title/path matching.
    @Test func linkResolutionFindsAnOpenDocumentByLowercasedDocID() async throws {
        let docID = UUID().uuidString
        let (document, _) = try makeShownDocument(
            docID: docID, nodeIDs: ["ROOT-\(UUID().uuidString)"])
        defer { document.close() }

        let target = await ExternalLinkRouter().resolve(docID: docID.lowercased())

        #expect(target?.docID == docID)
    }
}
