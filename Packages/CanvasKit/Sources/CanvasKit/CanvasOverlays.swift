import AppKit
import CoreGraphics
import Foundation
import MapCore
import QuartzCore

/// The F-FOC overlay surface of the canvas: find-highlight rings
/// (F-FOC-3 — a ring layer per match, never a re-raster of the nodes)
/// and the Focus/Zen dimming (F-FOC-1/2 — a plain opacity write per
/// layer, again never a re-raster). One object owns the state so the
/// hooks inside `CanvasView` itself stay one-liners.
///
/// Rings live as direct children of the layer tree's root, in model
/// space with the camera transform (the same geometry the selection
/// rings use inside `content`), one level above the whole content
/// subtree and below the rubber band. Dimming writes `opacity` on the
/// pooled node layers and branch shape layers; it is re-applied after
/// every scene application and camera change because those can realize
/// fresh layers at full opacity.
@MainActor
public final class CanvasOverlays {
    let dragHint = DragHintView()
    /// SPEC F-FOC-1: everything outside the focus set dims to 15%.
    public static let dimmedOpacity: Float = 0.15
    static let matchRingName = "arbor-find-ring"
    static let currentRingName = "arbor-find-current-ring"
    private static let fadeDuration: CFTimeInterval = 0.2

    /// The ids that stay fully opaque; nil when nothing is dimmed.
    private var dimmingIDs: Set<String>?
    private var matchRings: [String: CAShapeLayer] = [:]
    private var currentRing: CAShapeLayer?
    private var dropRing: CAShapeLayer?

    // MARK: state (host + test introspection)

    /// True while Focus or Zen dims everything outside its set.
    public var isDimmingActive: Bool { dimmingIDs != nil }

    /// The ids currently kept at full opacity, or nil when not dimming.
    public var activeDimmingIDs: Set<String>? { dimmingIDs }

    /// The node ids with a find-highlight ring.
    public var findHighlightedIDs: Set<String> { Set(matchRings.keys) }

    /// The emphasized (current-match) node id, if any.
    public var currentHighlightID: String?

    // MARK: dimming (F-FOC-1/2)

    /// Dims every node and branch layer outside `focusIDs` to 15%
    /// opacity (an opacity write per layer — SPEC §11.4's invariant:
    /// no re-raster). Re-applying with the same set is cheap and is
    /// what the scene/camera sync paths do.
    public func applyDimming(_ canvas: CanvasView, focusIDs: Set<String>, animated: Bool) {
        dimmingIDs = focusIDs
        writeLayerOpacities(canvas, animated: animated && !reduceMotion)
    }

    /// Lifts the dimming: every layer back at full opacity.
    public func clearDimming(_ canvas: CanvasView, animated: Bool) {
        guard dimmingIDs != nil else { return }
        dimmingIDs = nil
        CATransaction.begin()
        CATransaction.setDisableActions(!(animated && !reduceMotion))
        if animated && !reduceMotion {
            CATransaction.setAnimationDuration(Self.fadeDuration)
        }
        for layer in canvas.layerTree.nodeLayers.values {
            layer.opacity = 1
        }
        for layer in canvas.layerTree.branchLayers.values {
            layer.opacity = 1
        }
        CATransaction.commit()
    }

    private func writeLayerOpacities(_ canvas: CanvasView, animated: Bool) {
        guard let dimmingIDs else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(Self.fadeDuration)
        }
        for (id, layer) in canvas.layerTree.nodeLayers {
            layer.opacity = dimmingIDs.contains(id) ? 1 : Self.dimmedOpacity
        }
        for (key, layer) in canvas.layerTree.branchLayers {
            layer.opacity = dimmingIDs.contains(key.childID) ? 1 : Self.dimmedOpacity
        }
        CATransaction.commit()
    }

    // MARK: find rings (F-FOC-3)

    /// A soft ring around every matched node in the scene, with the
    /// current match emphasized in the accent color. Rebuilds from
    /// scratch — matches move rarely and the layer count is small.
    public func showFindHighlights(_ canvas: CanvasView, matchIDs: Set<String>, currentID: String?) {
        clearFindHighlights()
        currentHighlightID = currentID
        guard let scene = canvas.scene else { return }
        let host = canvas.layerTree.content
        let camera = canvas.camera
        for id in matchIDs.sorted() {
            guard let path = Self.ringPath(of: id, in: scene) else { continue }
            let ring = makeRing(path, camera: camera, name: Self.matchRingName)
            ring.strokeColor = NSColor.systemYellow.withAlphaComponent(0.85).cgColor
            ring.lineWidth = 2.5 / camera.scale
            ring.zPosition = 2.5
            host.addSublayer(ring)
            matchRings[id] = ring
        }
        if let currentID, let path = Self.ringPath(of: currentID, in: scene) {
            let ring = makeRing(path, camera: camera, name: Self.currentRingName)
            ring.strokeColor = NSColor.controlAccentColor.cgColor
            ring.lineWidth = 3.5 / camera.scale
            ring.zPosition = 2.6
            host.addSublayer(ring)
            currentRing = ring
        }
    }

    /// Removes every find ring.
    public func clearFindHighlights() {
        for ring in matchRings.values {
            ring.removeFromSuperlayer()
        }
        matchRings.removeAll()
        currentRing?.removeFromSuperlayer()
        currentRing = nil
        currentHighlightID = nil
    }

    // MARK: external-drop target highlight (SPEC §6.2)

    /// The node under an in-flight external drop, or nil. The ring is
    /// pure view state: dropping a file must not move the selection.
    public private(set) var dropHighlightID: String?

    /// Rings the node an external drag would land on (nil clears it).
    public func showDropHighlight(_ canvas: CanvasView, id: String?) {
        guard dropHighlightID != id else { return }
        clearDropHighlight()
        guard let id, let node = canvas.scene?.nodes[id] else { return }
        let camera = canvas.camera
        let ring = makeRing(CanvasLayerTree.ringPath(node: node), camera: camera, name: "arbor-drop-ring")
        ring.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor
        ring.lineWidth = 3 / camera.scale
        ring.zPosition = 2.7
        canvas.layerTree.content.addSublayer(ring)
        dropRing = ring
        dropHighlightID = id
    }

    /// Removes the drop-target ring.
    public func clearDropHighlight() {
        dropRing?.removeFromSuperlayer()
        dropRing = nil
        dropHighlightID = nil
    }

    // MARK: sync (called by the one-line CanvasView hooks)

    /// After a scene application: relayouts moved the node frames, so
    /// the ring paths follow, rings of vanished nodes drop out, and
    /// dimming re-applies (freshly realized layers start at full
    /// opacity).
    public func sceneDidApply(_ canvas: CanvasView) {
        guard let scene = canvas.scene else {
            clearFindHighlights()
            clearDropHighlight()
            return
        }
        var droppedMatchIDs: [String] = []
        for (id, ring) in matchRings {
            if let path = Self.ringPath(of: id, in: scene) {
                ring.path = path
            } else {
                droppedMatchIDs.append(id)
                ring.removeFromSuperlayer()
            }
        }
        for id in droppedMatchIDs {
            matchRings.removeValue(forKey: id)
        }
        if let currentID = currentHighlightID {
            if let path = Self.ringPath(of: currentID, in: scene), let ring = currentRing {
                ring.path = path
            } else {
                currentRing?.removeFromSuperlayer()
                currentRing = nil
                currentHighlightID = nil
            }
        }
        if let dropID = dropHighlightID {
            if let node = scene.nodes[dropID], let ring = dropRing {
                ring.path = CanvasLayerTree.ringPath(node: node)
            } else {
                clearDropHighlight()
            }
        }
        writeLayerOpacities(canvas, animated: false)
    }

    /// After a camera change: the rings' model-space transform and
    /// line widths re-pin, and dimming re-applies to whatever the new
    /// viewport realized.
    public func cameraDidChange(_ canvas: CanvasView) {
        let camera = canvas.camera
        for ring in matchRings.values {
            ring.transform = CanvasLayerTree.modelSpaceTransform(for: camera)
            ring.lineWidth = 2.5 / camera.scale
        }
        if let ring = currentRing {
            ring.transform = CanvasLayerTree.modelSpaceTransform(for: camera)
            ring.lineWidth = 3.5 / camera.scale
        }
        if let ring = dropRing {
            ring.transform = CanvasLayerTree.modelSpaceTransform(for: camera)
            ring.lineWidth = 3 / camera.scale
        }
        writeLayerOpacities(canvas, animated: false)
    }

    // MARK: test seams

    /// The realized node layer's opacity, or nil when the id has no
    /// layer (outside the visible rect).
    public func nodeLayerOpacity(_ canvas: CanvasView, id: String) -> Float? {
        canvas.layerTree.nodeLayers[id]?.opacity
    }

    /// The dimming POLICY for `id`, independent of whether the node's
    /// layer is currently realized (culling): full opacity inside the
    /// focus set, 15% outside, nil when nothing is dimmed.
    public func dimmingOpacity(for id: String) -> Float? {
        guard let dimmingIDs else { return nil }
        return dimmingIDs.contains(id) ? 1 : Self.dimmedOpacity
    }

    /// The number of live find rings (matches + current emphasis).
    public var findRingCount: Int {
        matchRings.count + (currentRing != nil ? 1 : 0)
    }

    // MARK: internals

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Around a node, a drawing, or the words on a line.
    private static func ringPath(of id: String, in scene: CanvasScene) -> CGPath? {
        if let node = scene.nodes[id] { return CanvasLayerTree.ringPath(node: node) }
        guard let drawing = scene.drawings.first(where: { $0.element.id == id }) else { return nil }
        let frame = drawing.route == nil ? drawing.frame : drawing.labelBox ?? drawing.frame
        return CGPath(
            roundedRect: frame.insetBy(dx: -6, dy: -6), cornerWidth: 10, cornerHeight: 10, transform: nil)
    }

    private func makeRing(_ path: CGPath, camera: Camera, name: String) -> CAShapeLayer {
        let ring = CAShapeLayer()
        ring.name = name
        ring.fillColor = nil
        ring.path = path
        ring.transform = CanvasLayerTree.modelSpaceTransform(for: camera)
        return ring
    }
}
