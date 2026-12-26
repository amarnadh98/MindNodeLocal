import CoreGraphics
import Foundation

/// The §7.6 camera move: 500 ms ease-in-out cubic (inside the spec's
/// 450–600 ms band), decidable headlessly — `CameraEasing` is pure,
/// and the tween itself only advances a clock and hands each
/// interpolated camera to a step closure.
public enum CameraEasing {
    /// 500 ms, inside SPEC §7.6's 450–600 ms camera band.
    public static let focusDuration: CFTimeInterval = 0.5

    /// The slide-change camera duration for presentations: 600 ms,
    /// the top of §7.6's 450–600 ms camera band.
    public static let slideDuration: CFTimeInterval = 0.6
    /// Zoom steps and jumps the user repeats: short enough to chain.
    public static let stepDuration: CFTimeInterval = 0.2
    /// Fit / zoom to selection / smart magnify.
    public static let fitDuration: CFTimeInterval = 0.38
    /// §7.6 Reduce Motion: camera moves become a 120 ms crossfade.
    public static let reduceMotionCrossfade: CFTimeInterval = 0.12

    /// The slide tween duration honoring the motion preference.
    public static func slideDuration(reduceMotion: Bool) -> CFTimeInterval {
        reduceMotion ? 0 : slideDuration
    }

    /// Cubic ease-in-out, clamped to 0…1 (same curve as `value(at:)`).
    public static func easeInOutCubic(_ progress: Double) -> Double {
        value(at: progress)
    }

    /// Cubic ease-in-out: 0 at t=0, 1 at t=1, slow at both ends.
    public static func value(at progress: Double) -> Double {
        let clamped = min(max(progress, 0), 1)
        return clamped < 0.5
            ? 4 * clamped * clamped * clamped
            : 1 - pow(-2 * clamped + 2, 3) / 2
    }

    /// The camera `progress` (0…1) of the way from `start` to `end`.
    public static func interpolate(from start: Camera, to end: Camera, progress: Double) -> Camera {
        blend(from: start, to: end, fraction: value(at: progress))
    }

    /// Fast start, soft landing: for moves the user just asked for.
    public static func easeOut(_ progress: Double) -> Double {
        1 - pow(1 - min(max(progress, 0), 1), 3)
    }

    /// The camera `fraction` of the way along. Scale moves geometrically
    /// (equal steps look equal) and the origin follows so that the screen
    /// point both cameras agree on never drifts.
    static func blend(from start: Camera, to end: Camera, fraction: Double) -> Camera {
        if fraction <= 0 { return start }
        if fraction >= 1 { return end }
        let scale = start.scale * pow(end.scale / start.scale, fraction)
        let span = 1 / end.scale - 1 / start.scale
        let along =
            abs(end.scale / start.scale - 1) < 0.001
            ? fraction : (1 / scale - 1 / start.scale) / span
        return Camera(
            origin: CGPoint(
                x: start.origin.x + (end.origin.x - start.origin.x) * along,
                y: start.origin.y + (end.origin.y - start.origin.y) * along),
            scale: scale)
    }
}

/// Drives one animated camera move (focus-mode zoom-to-fit and its
/// exit restore) on a ~60 Hz main-actor task. Reduce Motion collapses
/// the whole move to a single immediate step (SPEC §7.6: durations
/// become 0). Starting a new move cancels the running one.
@MainActor
public final class CameraTween {
    public init() {}

    private var task: Task<Void, Never>?

    /// True while a tween is ticking.
    public var isRunning: Bool { task != nil }

    /// Animates from `from` to `to` over `duration`, calling `step`
    /// per frame (~60 Hz) with the interpolated camera and `finish`
    /// once at the end.
    public func run(
        from: Camera,
        to: Camera,
        duration: CFTimeInterval = CameraEasing.focusDuration,
        reduceMotion: Bool,
        step: @escaping (Camera) -> Void,
        finish: (() -> Void)? = nil
    ) {
        cancel()
        guard !reduceMotion, duration > 0 else {
            step(to)
            finish?()
            return
        }
        let beganAt = Date()
        let frame = Duration.milliseconds(16)
        task = Task { [weak self] in
            step(from)
            while !Task.isCancelled {
                try? await Task.sleep(for: frame)
                guard !Task.isCancelled else { return }
                let elapsed = Date().timeIntervalSince(beganAt)
                guard let self else { return }
                if elapsed >= duration {
                    self.task = nil
                    step(to)
                    finish?()
                    return
                }
                step(CameraEasing.interpolate(from: from, to: to, progress: elapsed / duration))
            }
        }
    }

    /// Stops the tween without snapping to the target.
    public func cancel() {
        task?.cancel()
        task = nil
    }
}
