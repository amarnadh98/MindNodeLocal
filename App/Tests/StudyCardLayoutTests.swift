import AppKit
import CanvasKit
import MapCore
import MapRender
import Testing

@testable import Arbor

/// The study card (F-STD-4): readable at any length, one card at a time.
@MainActor
struct StudyCardLayoutTests {
    private func makeView() -> StudySessionView {
        let view = StudySessionView(
            frame: NSRect(x: 0, y: 0, width: 720, height: 560),
            styling: .standard(theme: BuiltInThemes.theme(id: BuiltInThemes.defaultID), variant: .dark))
        view.setCard(front: "Caching", breadcrumb: "Systems", progress: "1 of 2")
        view.layoutSubtreeIfNeeded()
        return view
    }

    @Test func aShortCardIsCentredClearOfTheMinimap() throws {
        let view = makeView()
        #expect(view.cardScroll.frame.minY >= view.minimap.frame.maxY)
        view.revealAnswers(["Eviction", "Write-through"], reduceMotion: true)
        let column = try #require(view.cardScroll.documentView)
        #expect(column.frame.height <= view.cardScroll.contentSize.height)
        let last = try #require(view.answerFields.last)
        #expect(column.bounds.contains(last.frame) && last.frame.height > 10)
    }

    @Test func longAnswersWrapAndScroll() throws {
        let view = makeView()
        let long = String(repeating: "a long line about caches and what they keep ", count: 8)
        view.revealAnswers([String](repeating: long, count: 10), reduceMotion: false)
        let column = try #require(view.cardScroll.documentView)
        #expect(column.frame.height > view.cardScroll.contentSize.height)
        for (one, next) in zip(view.answerFields, view.answerFields.dropFirst()) {
            #expect(one.frame.maxY <= next.frame.minY)
        }
        #expect(column.bounds.contains(try #require(view.answerFields.last).frame))
        #expect(view.cardScroll.frame.maxY <= view.bounds.height - 56, "off the buttons")
    }

    @Test func theNextCardAndTheSummaryStartClean() async throws {
        let view = makeView()
        view.revealAnswers(["One", "Two", "Three"], reduceMotion: false)
        view.setCard(front: "Next", breadcrumb: "", progress: "2 of 2")
        try await Task.sleep(for: .milliseconds(200))
        #expect(view.answerFields.isEmpty && !view.revealed)
        view.showSummary(["Session complete"])
        #expect(view.cardScroll.isHidden && view.minimap.isHidden)
    }

    @Test func aMapWithoutCardsSaysHowToGetSome() {
        let view = makeView()
        view.showEmptyState(hasCards: false, dueOnly: false)
        #expect(view.summaryFields.first?.stringValue == "No cards yet")
        view.showEmptyState(hasCards: true, dueOnly: false)
        #expect(view.summaryFields.first?.stringValue.contains("caught up") == true)
    }

    @Test func theMinimapMarksTheCardsNode() throws {
        let (document, controller) = try GoldenScenarioThreeTests.makeShownUntitledDocument()
        defer { document.close() }
        let root = try #require(document.model.roots.first)
        // A tall drawing below puts the node well above the middle.
        let frame = try #require(controller.canvas.scene?.nodes[root]?.frame)
        controller.board.insert(
            [
                DrawElement(
                    id: "low", kind: .rectangle, x: frame.minX, y: frame.maxY + 300, width: 80, height: 80, seed: 1)
            ],
            name: "Add")
        let scene = try #require(controller.canvas.scene)
        let map = SessionMinimapView(frame: NSRect(origin: .zero, size: SessionMinimapView.preferredSize))
        map.setScene(scene, highlight: nil)
        func image() throws -> NSBitmapImageRep {
            let image = try #require(map.bitmapImageRepForCachingDisplay(in: map.bounds))
            map.cacheDisplay(in: map.bounds, to: image)
            return image
        }
        let place = MinimapProjection.fit(sceneBounds: scene.bounds, in: map.bounds.size, padding: 8)
        let spot = try #require(place).rect(for: frame)
        let bitmap = try image()
        let scale = CGFloat(bitmap.pixelsWide) / map.bounds.width
        let node = bitmap.colorAt(x: Int(spot.midX * scale), y: Int(spot.midY * scale))
        let mirrored = bitmap.colorAt(x: Int(spot.midX * scale), y: Int((map.bounds.height - spot.midY) * scale))
        #expect(node != mirrored, "the node is drawn where the marker goes")
    }
}
