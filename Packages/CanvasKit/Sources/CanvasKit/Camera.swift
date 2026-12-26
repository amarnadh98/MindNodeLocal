import CoreGraphics

/// The canvas camera. `origin` is the model-space point at the viewport's top-left corner;
/// `scale` is the zoom factor applied from model space to screen space.
public struct Camera: Sendable, Equatable {
    public var origin: CGPoint
    public var scale: CGFloat

    public init(origin: CGPoint = .zero, scale: CGFloat = 1.0) {
        self.origin = origin
        self.scale = scale
    }

    /// Converts a model-space point to screen (viewport) coordinates.
    public func screenPoint(for modelPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: (modelPoint.x - origin.x) * scale,
            y: (modelPoint.y - origin.y) * scale
        )
    }

    /// Converts a screen (viewport) point back to model space.
    public func modelPoint(for screenPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: screenPoint.x / scale + origin.x,
            y: screenPoint.y / scale + origin.y
        )
    }

    /// This camera at another zoom (clamped to the 10–400% range),
    /// keeping the model point under `anchor` fixed on screen.
    public func zoomed(to newScale: CGFloat, around anchor: CGPoint) -> Camera {
        let clamped = min(max(newScale, 0.1), 4)
        let model = modelPoint(for: anchor)
        return Camera(
            origin: CGPoint(x: model.x - anchor.x / clamped, y: model.y - anchor.y / clamped),
            scale: clamped)
    }

    /// The model-space rectangle visible in a viewport of the given size.
    public func visibleRect(viewportSize: CGSize) -> CGRect {
        CGRect(
            x: origin.x,
            y: origin.y,
            width: viewportSize.width / scale,
            height: viewportSize.height / scale
        )
    }
}
