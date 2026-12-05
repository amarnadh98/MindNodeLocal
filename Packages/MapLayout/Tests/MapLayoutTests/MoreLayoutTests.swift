import CoreGraphics
import Foundation
import Testing

@testable import MapLayout

/// F-LAY-5…8's structure-specific invariants: the generic suites
/// (`allStructures`) already prove every node once, root at origin, no
/// overlaps, determinism and incremental == full for these structures;
/// these pin each structure's own shape.
struct MoreLayoutTests {
    private func depth(of id: String, in tree: LayoutNode) -> Int? {
        func walk(_ node: LayoutNode, _ depth: Int) -> Int? {
            if node.id == id { return depth }
            for child in node.children {
                if let found = walk(child, depth + 1) { return found }
            }
            return nil
        }
        return walk(tree, 0)
    }

    @Test func treeListIndentsByDepthAndAccumulatesRows() throws {
        let spacing = LayoutSpacing.default
        let tree = sampleTree()
        let frames = TreeLayout.layout(root: tree, structure: .treeList, spacing: spacing)
        let indent = TreeListLayout.indent(spacing)
        let root = try #require(frames[tree.id])
        #expect(root.minX == 0 && root.minY == 0)

        for id in ids(of: tree) {
            let frame = try #require(frames[id])
            let depth = try #require(depth(of: id, in: tree))
            #expect(
                abs(frame.minX - CGFloat(depth) * indent) < 0.001,
                "\(id) sits on its depth's indent")
        }
        let aFrame = try #require(frames["a"])
        let a1Frame = try #require(frames["a1"])
        #expect(a1Frame.minY >= aFrame.maxY + spacing.siblingGap - 0.001, "pre-order rows stack")
    }

    @Test func radialWedgesAreProportionalToLeafCount() {
        let tree = node(
            "root", 100, 40,
            [
                node("one", 80, 24),
                node("two", 80, 24, [node("two-a", 60, 20), node("two-b", 60, 20)]),
                node(
                    "three", 80, 24,
                    [
                        node("three-a", 60, 20), node("three-b", 60, 20),
                        node("three-c", 60, 20),
                    ]),
            ])
        let wedges = RadialLayout.wedgeMap(root: tree)
        let one = wedges["one"]!
        let two = wedges["two"]!
        let three = wedges["three"]!
        #expect(abs(two.width / one.width - 2) < 0.001, "two leaves get twice the wedge")
        #expect(abs(three.width / one.width - 3) < 0.001, "three leaves get three times")
        #expect(abs((one.width + two.width + three.width) - 2 * CGFloat.pi) < 0.001)
    }

    /// A tiny subtree's proportional wedge would approach zero as its
    /// siblings grow, and the ring-fit radius `(r + gap/2)/sin(w/2)`
    /// would approach infinity. The wedge floor keeps the ring finite
    /// while larger siblings still take the proportional share.
    @Test func radialFloorsATinyWedgeInsteadOfBlowingUpTheRing() throws {
        let leaves = (0..<200).map { node("h\($0)", 80, 24) }
        let tree = node(
            "root", 100, 40,
            [
                node("huge", 80, 24, leaves),
                node("tiny", 60, 20),
            ])
        let wedges = RadialLayout.wedgeMap(root: tree)
        let tinyWedge = try #require(wedges["tiny"])
        #expect(tinyWedge.width >= RadialLayout.minimumWedge - 0.001)

        let frames = TreeLayout.layout(root: tree, structure: .radial)
        let root = try #require(frames["root"])
        let tiny = try #require(frames["tiny"])
        let radius = hypot(tiny.midX - root.midX, tiny.midY - root.midY)
        #expect(radius.isFinite)
        #expect(radius < 1_000, "the ring radius stays bounded on an unbalanced tree")
    }

    @Test func radialChildrenSurroundTheRoot() throws {
        let tree = sampleTree()
        let frames = TreeLayout.layout(root: tree, structure: .radial)
        let root = try #require(frames[tree.id])
        let center = CGPoint(x: root.midX, y: root.midY)
        var angles: [CGFloat] = []
        for child in tree.children {
            let frame = try #require(frames[child.id])
            #expect(hypot(frame.midX - center.x, frame.midY - center.y) > root.width / 2)
            angles.append(atan2(frame.midY - center.y, frame.midX - center.x))
        }
        let sorted = angles.sorted()
        #expect(sorted.last! - sorted.first! > .pi, "children fan around the full circle")
    }

    @Test func timelineAlternatesMilestonesAcrossTheSpine() throws {
        let spacing = LayoutSpacing.default
        let tree = sampleTree()
        let frames = TreeLayout.layout(root: tree, structure: .timeline, spacing: spacing)
        let root = try #require(frames[tree.id])
        let spineY = root.midY
        var previousX = -CGFloat.infinity
        for (index, child) in tree.children.enumerated() {
            let frame = try #require(frames[child.id])
            if index.isMultiple(of: 2) {
                #expect(frame.maxY <= spineY - spacing.rootGap + 0.001, "\(child.id) above")
            } else {
                #expect(frame.minY >= spineY + spacing.rootGap - 0.001, "\(child.id) below")
            }
            #expect(frame.midX > previousX, "milestones advance along the spine")
            previousX = frame.midX
        }
    }

    @Test func fishboneRibsAlternateAtSixtyDegrees() throws {
        let tree = sampleTree()
        let frames = TreeLayout.layout(root: tree, structure: .fishbone)
        let root = try #require(frames[tree.id])
        let head = CGPoint(x: root.maxX, y: root.midY)
        for (index, child) in tree.children.enumerated() {
            let frame = try #require(frames[child.id])
            let angle = atan2(frame.midY - head.y, frame.minX - head.x)
            #expect(
                abs(abs(angle) - CGFloat.pi / 3) < 0.001,
                "\(child.id) rib leaves at ±60°, got \(angle)")
            #expect((angle < 0) == index.isMultiple(of: 2), "\(child.id) alternates sides")
            for grandchild in child.children {
                let grandFrame = try #require(frames[grandchild.id])
                #expect(grandFrame.minX >= frame.maxX, "\(grandchild.id) is a horizontal bone")
            }
        }
    }

    @Test func incrementalEqualsFullForTheNewStructures() throws {
        let source = sourceBuilder()
        for structure in [LayoutStructure.radial, .treeList, .timeline, .fishbone] {
            let tree = sampleTree()
            let full = IncrementalLayout.update(
                rootID: tree.id, structure: structure, dirty: nil, source: source(tree))
            #expect(
                full.frames == TreeLayout.layout(root: tree, structure: structure),
                "\(structure) bootstrap")

            var edited = tree
            edited.children[2].size = CGSize(width: 140, height: 48)
            let editedFull = TreeLayout.layout(root: edited, structure: structure)
            let incremental = IncrementalLayout.update(
                rootID: edited.id, structure: structure, state: full.state,
                dirty: ["c"], source: source(edited))
            #expect(incremental.frames == editedFull, "\(structure) dirty chain == full")
        }
    }

    @Test func performanceOfTheNewStructures() {
        let tree = bigTree(nodeCount: 5_000)
        for structure in [LayoutStructure.radial, .treeList, .timeline, .fishbone] {
            _ = TreeLayout.layout(root: tree, structure: structure)
            var best: Double?
            for _ in 0..<5 {
                let start = DispatchTime.now()
                let frames = TreeLayout.layout(root: tree, structure: structure)
                let elapsed =
                    Double(
                        DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds)
                    / 1_000_000_000
                best = min(best ?? elapsed, elapsed)
                #expect(frames.count == 5_000)
            }
            let elapsed = best ?? 0
            print(
                "layout of 5000 nodes (\(structure.rawValue), best of 5): "
                    + String(format: "%.1f", elapsed * 1000) + " ms")
            #expect(elapsed < 1.0, "\(structure) layout must stay far under a second")
            #if !DEBUG
                let budget = ProcessInfo.processInfo.environment["CI"] == nil ? 0.010 : 0.020
                #expect(
                    elapsed < budget,
                    "\(structure) 5k-node full layout must meet the SPEC §11.8 10 ms budget")
            #endif
        }
    }
}

/// Materializes a tree as an incremental layout source (the sample trees
/// carry no pinned sides).
private func sourceBuilder() -> (LayoutNode) -> (String) -> LayoutSourceNode? {
    { root in
        var byID: [String: LayoutNode] = [:]
        func walk(_ node: LayoutNode) {
            byID[node.id] = node
            node.children.forEach(walk)
        }
        walk(root)
        return { id in
            guard let node = byID[id] else { return nil }
            return LayoutSourceNode(
                id: node.id, size: node.size, side: node.side,
                childIDs: node.children.map(\.id))
        }
    }
}
