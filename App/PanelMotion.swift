import AppKit
import QuartzCore
import os

/// How the panels of Control Center move: a spring without overshoot. Fitted to a recording of
/// macOS 27, frame by frame, because the system does not offer its own animation.
enum PanelMotion: Double {
    /// A module grows into its panel, or the panel shrinks back into the module.
    case morph = 0.25
    /// A panel disappears, together with the rest of Control Center.
    case fade = 0.18

    /// How much of the way is left: 1 at the start and almost 0 at the end.
    func remaining(after time: TimeInterval) -> CGFloat {
        let progress = 2 * .pi / rawValue * max(time, 0)
        return (1 + progress) * exp(-progress)
    }

    /// When less than a thousandth of the way is left.
    var duration: TimeInterval { rawValue * 1.5 }
}

/// Runs a motion in step with the display.
@MainActor
final class PanelAnimator: NSObject {
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private var motion = PanelMotion.fade
    private var step: (CGFloat) -> Void = { _ in }
    private var completion: () -> Void = {}
    private var frames: [CFTimeInterval] = []
    private let logger = Logger(subsystem: "com.baranyaigabor.tunebar", category: "motion")

    var isRunning: Bool { link != nil }

    /// Replaces a running motion, whose completion is then not called.
    /// `step` receives the part of the way that is left, and 0 at the end.
    func run(_ motion: PanelMotion, on screen: NSScreen?, step: @escaping (CGFloat) -> Void, completion: @escaping () -> Void = {}) {
        stop()
        guard let screen = screen ?? .main else {
            step(0)
            completion()
            return
        }
        self.motion = motion
        self.step = step
        self.completion = completion
        start = CACurrentMediaTime()
        frames = [start]
        step(1)
        let link = screen.displayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        frames.append(CACurrentMediaTime())
        let time = link.targetTimestamp - start
        guard time >= motion.duration else {
            step(motion.remaining(after: time))
            return
        }
        stop()
        step(0)
        let longest = zip(frames.dropFirst(), frames).map { $0 - $1 }.max() ?? 0
        logger.notice("\(String(describing: self.motion), privacy: .public): \(self.frames.count, privacy: .public) frames, longest gap \(Int(longest * 1000), privacy: .public) ms")
        let completion = completion
        step = { _ in }
        self.completion = {}
        completion()
    }
}
