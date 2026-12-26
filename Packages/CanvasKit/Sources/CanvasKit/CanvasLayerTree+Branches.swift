import CoreGraphics
import MapRender
import QuartzCore

/// Branch shape layers of the virtualized tree (SPEC §11.4): culling
/// bounds, the tapered/staight path, and geometry-vs-color updates —
/// split out of `CanvasLayerTree` to keep the class body reviewable.
extension CanvasLayerTree {
    // MARK: branches

    /// A branch's conservative bounds for culling (same as the
    /// renderer's): the from→to box inflated by the wider end.
    static func branchBounds(_ branch: SceneBranch) -> CGRect {
        let width = max(branch.startWidth, branch.endWidth)
        return CGRect(
            x: min(branch.from.x, branch.to.x),
            y: min(branch.from.y, branch.to.y),
            width: abs(branch.to.x - branch.from.x),
            height: abs(branch.to.y - branch.from.y)
        ).insetBy(dx: -width, dy: -width)
    }

    static func branchPath(_ branch: SceneBranch) -> CGPath {
        // §7.4 line styles, after the child's branch override (ADR-0028):
        // tapered fills its offset polygon; curved/straight/elbow stroke;
        // `none` draws nothing.
        switch branch.lineStyle {
        case .tapered:
            return MapRender.BranchPath.tapered(
                from: branch.from, to: branch.to,
                startWidth: branch.startWidth, endWidth: branch.endWidth,
                axis: branch.axis)
        case .curved:
            return MapRender.BranchPath.cubic(from: branch.from, to: branch.to, axis: branch.axis)
        case .straight:
            return MapRender.BranchPath.straight(from: branch.from, to: branch.to)
        case .elbow:
            return MapRender.BranchPath.elbow(from: branch.from, to: branch.to, axis: branch.axis)
        case .none:
            return CGMutablePath()
        }
    }

    /// The branches' half of `realizeVisible`, with the same shape: place
    /// what stays, recycle what left, add what is new.
    func realizeBranches(
        _ scene: CanvasScene, camera: Camera, viewport: CGSize, reduceMotion: Bool
    ) {
        let expanded = Self.expandedVisibleRect(camera: camera, viewport: viewport)
        var kept = 0
        var fresh: [(key: BranchKey, branch: SceneBranch)] = []
        var hidden: [BranchKey] = []
        for original in scene.branches {
            let branch = dragShift.map { original.shifted(by: $0) } ?? original
            let key = BranchKey(parentID: branch.parentID, childID: branch.childID)
            let isVisible = expanded.intersects(Self.branchBounds(branch))
            if let existing = branchLayers[key] {
                kept += 1
                if isVisible {
                    configureBranchLayer(existing, branch: branch, camera: camera, reduceMotion: reduceMotion)
                } else {
                    hidden.append(key)
                }
            } else if isVisible {
                fresh.append((key, branch))
            }
        }
        if kept != branchLayers.count {
            // Some layers belong to branches the scene no longer has.
            let current = Set(scene.branches.map { BranchKey(parentID: $0.parentID, childID: $0.childID) })
            hidden += branchLayers.keys.filter { !current.contains($0) }
        }
        for key in hidden {
            if let layer = branchLayers.removeValue(forKey: key) { recycleBranchLayer(layer) }
        }
        fresh.sort { ($0.key.parentID, $0.key.childID) < ($1.key.parentID, $1.key.childID) }
        for (key, branch) in fresh {
            let layer = dequeueBranchLayer(key: key)
            branchLayers[key] = layer
            content.addSublayer(layer)
            layer.zPosition = 0
            configureBranchLayer(layer, branch: branch, camera: camera, reduceMotion: reduceMotion)
        }
    }

    func configureBranchLayer(
        _ layer: BranchVisualLayer, branch: SceneBranch, camera: Camera, reduceMotion: Bool
    ) {
        layer.transform = Self.modelSpaceTransform(for: camera)
        // M6 (F-PRE/§10): the branch dims with the weaker of its two
        // ends under a reveal overlay.
        if let overlay = revealOverlay {
            layer.opacity = Float(overlay.branchOpacity(parentID: branch.parentID, childID: branch.childID))
        } else if layer.opacity != 1 {
            layer.opacity = 1
        }
        guard let old = layer.branch else {
            applyBranchPath(layer, old: nil, branch: branch, reduceMotion: reduceMotion)
            return
        }
        let sameGeometry = old == branch
        let sameColor = SceneBranch.isSameColor(old, branch)
        if sameGeometry, sameColor { return }
        if !sameColor {
            layer.fillColor = branch.tapered ? branch.color : nil
            layer.strokeColor = branch.tapered ? nil : branch.color
        }
        if !sameGeometry {
            applyBranchPath(layer, old: old, branch: branch, reduceMotion: reduceMotion)
        } else {
            layer.branch = branch
        }
    }

    func applyBranchPath(
        _ layer: BranchVisualLayer, old: SceneBranch?, branch: SceneBranch, reduceMotion: Bool
    ) {
        let newPath = Self.branchPath(branch)
        // Path morphing needs identical element structure (§11.4); a
        // line-style switch changes it, so those repaint in place.
        let morphable = old?.lineStyle == branch.lineStyle
        if let old, !reduceMotion, morphable {
            // Identical element structure on both paths (fixed
            // 16-sample taper) — §11.4's requirement for path
            // animation.
            let morph = RelayoutAnimator.relayoutSpring(
                keyPath: "path",
                // Interrupted mid-morph: continue from what is on screen.
                from: layer.animation(forKey: "relayout-path") == nil
                    ? Self.branchPath(old) : layer.presentation()?.path ?? Self.branchPath(old),
                to: newPath)
            layer.add(morph, forKey: "relayout-path")
        }
        layer.path = newPath
        layer.fillColor = branch.tapered ? branch.color : nil
        layer.strokeColor = branch.tapered ? nil : branch.color
        layer.lineWidth = branch.tapered ? 0 : max(branch.startWidth, branch.endWidth)
        layer.branch = branch
    }
}
