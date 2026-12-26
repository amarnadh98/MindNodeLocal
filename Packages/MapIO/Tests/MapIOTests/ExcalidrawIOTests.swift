import Foundation
import MapCore
import Testing

@testable import MapIO

struct ExcalidrawIOTests {
    private let sample = """
        {"type":"excalidraw","version":2,"source":"https://example.test","elements":[
         {"id":"box","type":"rectangle","x":10,"y":20,"width":200,"height":80,"strokeColor":"#1971c2",
          "backgroundColor":"#a5d8ff","fillStyle":"solid","strokeWidth":2,"strokeStyle":"dashed","roughness":0,
          "opacity":50,"roundness":{"type":3},"groupIds":["inner","outer"],"seed":5},
         {"id":"t","type":"text","x":50,"y":50,"width":60,"height":25,"text":"API\\nGateway","originalText":"API Gateway",
          "fontSize":28,"fontFamily":3,"textAlign":"left","containerId":"box"},
         {"id":"gone","type":"ellipse","x":0,"y":0,"width":9,"height":9,"isDeleted":true},
         {"id":"a","type":"arrow","x":210,"y":60,"width":90,"height":10,"points":[[0,0],[90,10]],
          "startBinding":{"elementId":"box","focus":0,"gap":1},"endBinding":{"elementId":"gone","focus":0,"gap":1},
          "startArrowhead":null,"endArrowhead":"triangle","strokeColor":"#123456"},
         {"id":"note","type":"text","x":0,"y":200,"width":60,"height":25,"text":"free","fontSize":20},
         {"id":"pic","type":"image","x":0,"y":300,"width":60,"height":25},
         {"id":"later","type":"hologram","x":0,"y":0}
        ],"appState":{},"files":{}}
        """

    @Test func readsShapesLabelsAndAttachments() throws {
        let model = try ExcalidrawIO.importDocument(Data(sample.utf8))
        #expect(MapValidator.validate(model).isEmpty)
        let elements = try #require(model.drawings)
        #expect(elements.map(\.id) == ["box", "a", "note", "pic"])
        let box = elements[0]
        #expect(box.text == "API Gateway" && box.group == "outer")
        #expect(box.style.stroke == "blue" && box.style.fill == "blue" && box.style.fillStyle == .solid)
        #expect(box.style.font == .mono && box.style.fontSize == 28 && box.style.align == .left)
        #expect(box.style.dash == .dashed && box.style.sloppiness == .clean && box.style.opacity == 0.5)
        let arrow = elements[1]
        #expect(arrow.points == [ModelOffset(x: 210, y: 60), ModelOffset(x: 300, y: 70)])
        #expect(arrow.start?.target == "box" && arrow.end == nil, "a dangling attachment is dropped")
        #expect(arrow.style.endHead == .triangle && arrow.style.stroke == "#123456")
        #expect(elements[3].text == "Image", "an image keeps its place")
    }

    @Test func everyKindSurvivesARoundTrip() throws {
        var elements = DrawElement.Kind.allCases.filter(\.isShape).enumerated().map { index, kind in
            DrawElement(
                id: kind.rawValue, kind: kind, x: Double(index) * 100, y: 5, width: 80, height: 60,
                text: "\(kind)", style: DrawStyle(stroke: "teal", fill: "pink"), seed: index + 1)
        }
        elements.append(
            DrawElement(
                id: "link", kind: .arrow, seed: 3, start: DrawBinding(target: "cloud", fx: 0.25, fy: 0.5),
                end: DrawBinding(target: "cylinder")))
        elements[elements.count - 1].setPoints([ModelOffset(x: 9, y: 90), ModelOffset(x: 4, y: 70)])
        elements[elements.count - 1].text = "publishes"
        elements[0].angle = 0.6
        let back = try ExcalidrawIO.importElements(ExcalidrawIO.exportDocument(elements))
        #expect(back[0].angle == 0.6 && back[1].angle == nil)
        #expect(back.map(\.id) == elements.map(\.id) && back.map(\.kind) == elements.map(\.kind))
        #expect(back.map(\.text) == elements.map(\.text))
        #expect(back[0].style == elements[0].style)
        #expect(back.last?.points == elements.last?.points && back.last?.start == elements.last?.start)
    }

    @Test func readsBothKindsOfShapeLibrary() throws {
        let box = #"{"id":"a","type":"rectangle","x":1,"y":2,"width":30,"height":40}"#
        let new = #"{"type":"excalidrawlib","version":2,"libraryItems":[{"name":"Queue","elements":[\#(box)]}]}"#
        let old = #"{"type":"excalidrawlib","version":1,"library":[[\#(box)],[]]}"#
        let named = try ExcalidrawIO.importLibrary(Data(new.utf8))
        #expect(named.count == 1 && named[0].name == "Queue" && named[0].elements[0].kind == .rectangle)
        let bare = try ExcalidrawIO.importLibrary(Data(old.utf8))
        #expect(bare.count == 1 && bare[0].name == nil && bare[0].elements[0].height == 40)
        #expect(throws: DocumentIOError.self) { try ExcalidrawIO.importLibrary(Data("{}".utf8)) }
    }

    /// The habits of published libraries: filled outlines made of lines,
    /// shapes without a border, corners told the old way, deleted leftovers.
    @Test func readsWhatPublishedLibrariesContain() throws {
        let json = #"""
            {"type":"excalidrawlib","version":1,"library":[[
              {"id":"area","type":"line","x":10,"y":20,"width":100,"height":80,"angle":0,"strokeColor":"#000000",
               "backgroundColor":"#4c6ef5","fillStyle":"solid","strokeWidth":1,"strokeStyle":"solid","roughness":0,
               "opacity":100,"groupIds":["g1","g2"],"strokeSharpness":"round","seed":1968410350,"isDeleted":false,
               "boundElementIds":null,"points":[[0,0],[100,0],[100,80],[0,80],[0,0]],
               "startBinding":null,"endBinding":null,"startArrowhead":null,"endArrowhead":null},
              {"id":"plain","type":"rectangle","x":0,"y":0,"width":50,"height":50,"strokeColor":"transparent",
               "backgroundColor":"white","strokeSharpness":"sharp","groupIds":["g2"]},
              {"id":"ghost","type":"rectangle","x":0,"y":0,"width":50,"height":50,"strokeColor":"transparent",
               "backgroundColor":"transparent"},
              {"id":"gone","type":"ellipse","x":0,"y":0,"width":5,"height":5,"isDeleted":true}
            ]]}
            """#
        let elements = try #require(try ExcalidrawIO.importLibrary(Data(json.utf8)).first?.elements)
        #expect(elements.map(\.id) == ["area", "plain"])
        #expect(elements[0].isFilledLoop && elements[0].style.fill == "#4C6EF5")
        #expect(elements[0].style.route == .curved && elements[0].group == "g2" && elements[1].group == "g2")
        #expect(!elements[1].style.hasStroke && elements[1].style.fill == "#FFFFFF" && !elements[1].style.rounded)
        let back = try ExcalidrawIO.importElements(ExcalidrawIO.exportDocument(elements))
        #expect(back.map(\.style) == elements.map(\.style))
    }

    @Test func rejectsWhatIsNotADrawing() {
        #expect(throws: DocumentIOError.self) { try ExcalidrawIO.importDocument(Data("{}".utf8)) }
        #expect(throws: DocumentIOError.self) {
            try ExcalidrawIO.importDocument(Data(#"{"elements":[]}"#.utf8))
        }
        #expect(ExcalidrawIO.pastedElements("just words about excalidraw") == nil)
        #expect(ExcalidrawIO.pastedElements(sample)?.count == 4)
    }
}
