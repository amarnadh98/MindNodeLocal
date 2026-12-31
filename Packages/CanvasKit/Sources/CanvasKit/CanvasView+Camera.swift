import AppKit
import CoreGraphics
import QuartzCore

/// One programmatic camera move in flight.
@MainActor
final class CameraAnimation: NSObject {
    let from: Camera
    let to: Camera
    let duration: CFTimeInterval
    let began = CACurrentMediaTime()
    weak var canvas: CanvasView?
    var link: CADisplayLink?

    init(from: Camera, to: Camera, duration: CFTimeInterval, canvas: CanvasView) {
        self.from = from
        self.to = to
        self.duration = duration
        self.canvas = canvas
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let canvas, canvas.cameraAnimation === self else {
            link.invalidate()
            return
        }
        // Aim at the frame being prepared, not the one just shown.
        let progress = (link.targetTimestamp - began) / duration
        if progress >= 1 {
            canvas.cancelCameraAnimation()
            canvas.camera = to
        } else {
            canvas.camera = CameraEasing.blend(
                from: from, to: to, fraction: CameraEasing.easeOut(progress))
        }
    }
}

/// Animated camera moves (SPEC §7.6), driven by the view's display link
/// so they run at the screen's own refresh rate.
extension CanvasView {
    /// Where the camera is headed: the running move's target, else the
    /// camera itself. Repeated commands compose from here.
    public var cameraDestination: Camera { cameraAnimation?.to ?? camera }

    /// Moves the camera, animated when there is a screen to animate on.
    /// Off-window, under Reduce Motion and for `duration` 0 it lands at once.
    public func moveCamera(to target: Camera, duration: CFTimeInterval) {
        cancelCameraAnimation()
        guard target != camera else { return }
        guard duration > 0, window?.isVisible == true, !MotionPreferences.reduceMotion else {
            camera = target
            return
        }
        let animation = CameraAnimation(from: camera, to: target, duration: duration, canvas: self)
        let link = displayLink(target: animation, selector: #selector(CameraAnimation.tick(_:)))
        link.add(to: .main, forMode: .common)
        animation.link = link
        cameraAnimation = animation
    }

    /// Any direct manipulation takes the camera over where it is.
    func cancelCameraAnimation() {
        cameraAnimation?.link?.invalidate()
        cameraAnimation = nil
    }
}
