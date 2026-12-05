import CoreGraphics
import Foundation
import MapCore
import MapRender
import Testing

@testable import CanvasKit

/// The exclusive selection contract (F-REL-1/2, ADR-0040) and the
/// low-zoom boundary hit band: a node selection always clears the
/// relation selections, whichever route sets it (outline sidebar, arrow
/// keys), and a zoomed-out boundary never steals clicks from the member
/// nodes it wraps.
@MainActor
struct RelationSelectionTests {
    private let viewport = CGSize(width: 800, height: 600)

    private func model() -> MapModel {
        var model = MapModel.emptyDocument(docID: "relation-selection")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let rootID = "root"
        model.nodes[rootID] = Node(
            id: rootID, title: NodeTitle(text: "Root"), structure: "mindmap.right",
            created: date, modified: date)
        model.roots = [rootID]
        for id in ["a", "b"] {
            model.nodes[id] = Node(
                id: id, parent: rootID, title: NodeTitle(text: id),
                created: date, modified: date)
            model.nodes[rootID]?.children.append(id)
        }
        model.connections = [Connection(id: "conn", from: "a", to: "b")]
        model.boundaries = [Boundary(id: "bd", nodes: ["a", "b"])]
        return model
    }

    private func makeView(scale: CGFloat = 1) throws -> (CanvasView, CanvasScene) {
        let model = model()
        let scene = SceneGeometry.build(
            model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer)
        let view = CanvasView(frame: NSRect(origin: .zero, size: viewport))
        view.dragModel = model
        view.scene = scene
        if scale != 1 {
            view.camera = Camera(origin: .zero, scale: scale)
        }
        return (view, scene)
    }

    private func boundaryStrokePoint(_ boundary: SceneBoundary) -> CGPoint {
        CGPoint(x: boundary.bounds.midX, y: boundary.bounds.minY)
    }

    @Test func outlineNodeSelectionClearsTheBoundarySelection() throws {
        let (view, scene) = try makeView()
        let boundary = try #require(scene.boundaries.first)
        var relationChanges = 0
        view.onRelationSelectionChange = { relationChanges += 1 }

        // The outline click path: the boundary's stroke selects it.
        let strokePoint = view.camera.screenPoint(for: boundaryStrokePoint(boundary))
        #expect(view.handleBoundaryMouseDown(strokePoint))
        #expect(view.selectedBoundaryIDs == ["bd"])
        relationChanges = 0

        // The outline sidebar / menu route: `setSelection` — the
        // boundary selection and its inspector/⌫ context must go.
        view.setSelection(["a"])
        #expect(view.selection == ["a"])
        #expect(view.selectedBoundaryIDs.isEmpty)
        #expect(view.selectedConnectionIDs.isEmpty)
        #expect(relationChanges == 1, "one notified relation-selection change")
    }

    @Test func arrowKeyNavigationClearsTheBoundarySelection() throws {
        let (view, _) = try makeView()
        // A programmatic relation selection (e.g. selecting the boundary
        // right after creating it) can coexist with a stale node
        // selection; the next arrow-key step must clear it.
        view.setSelection(["root"])
        view.setBoundarySelection(["bd"])
        #expect(view.selectedBoundaryIDs == ["bd"])

        view.navigate(.right, extending: false)
        #expect(!view.selection.isEmpty)
        #expect(view.selection != ["root"], "the arrow moved the selection")
        #expect(view.selectedBoundaryIDs.isEmpty)
        #expect(view.selectedConnectionIDs.isEmpty)
    }

    @Test func connectionSelectionFollowsTheNodeSelectionReset() throws {
        let (view, _) = try makeView()
        view.setConnectionSelection(["conn"])
        #expect(view.selectedConnectionIDs == ["conn"])

        view.setSelection(["a"])
        #expect(view.selectedConnectionIDs.isEmpty)
        #expect(view.selectedBoundaryIDs.isEmpty)
    }

    @Test func zoomedOutBoundaryBandNeverCoversMemberFrames() throws {
        let (view, scene) = try makeView(scale: 0.25)
        let boundary = try #require(scene.boundaries.first)
        let member = try #require(scene.nodes["a"]?.frame)

        // 16 model points inside the member's left edge: past the
        // boundary's 14 pt padding, so the clamped band cannot reach it
        // (the unclamped screen tolerance would be 6 / 0.25 = 24).
        let justInside = CGPoint(x: member.minX + 2, y: member.midY)
        #expect(
            RelationGeometry.boundaryID(
                at: justInside, tolerance: RelationGeometry.hitTolerance / 0.25,
                in: scene.boundaries) == nil)
        // The outline stroke itself is still selectable at the same zoom.
        #expect(
            RelationGeometry.boundaryID(
                at: boundaryStrokePoint(boundary), tolerance: RelationGeometry.hitTolerance / 0.25,
                in: scene.boundaries) == "bd")

        // Through the view: the node under the point wins and the
        // boundary is not hit.
        let screenPoint = view.camera.screenPoint(for: justInside)
        #expect(view.nodeID(at: screenPoint) == "a")
        #expect(view.boundaryID(at: screenPoint) == nil)
    }
}
