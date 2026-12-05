import Testing

@testable import MapCore

/// F-REL-5: links and the Concept Index lowercase doc/node ids, while
/// model ids are upper-case UUID strings — so link targets resolve
/// through `MapModel.nodeID(matching:)`, which returns the model's own
/// spelling.
struct NodeIDResolutionTests {
    private let nodeID = "0B5A7C1E-2D3F-4A5B-8C9D-0E1F2A3B4C5D"

    private func model() -> MapModel {
        var model = MapModel.emptyDocument(docID: "2F1C3A4B-5D6E-4F70-8A9B-0C1D2E3F4A5B")
        model.nodes[nodeID] = Node(id: nodeID, title: NodeTitle(text: "linked"))
        model.roots = [nodeID]
        return model
    }

    @Test func resolvesALowercasedLinkIDToTheModelsSpelling() {
        #expect(model().nodeID(matching: nodeID.lowercased()) == nodeID)
    }

    @Test func exactIDsResolveAsThemselves() {
        #expect(model().nodeID(matching: nodeID) == nodeID)
    }

    @Test func unknownIDsResolveToNil() {
        #expect(model().nodeID(matching: "not-a-node") == nil)
        #expect(model().nodeID(matching: "") == nil)
    }
}
