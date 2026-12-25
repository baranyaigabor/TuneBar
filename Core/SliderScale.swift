import Foundation

/// Value rules for `CapsuleSlider`, kept free of UI so they can be tested.
struct SliderScale: Equatable, Sendable {
    static let volume = SliderScale(range: 0...1, step: 0.05, detents: [0, 1])
    /// App volume: 100% sits in the middle and snaps, because an app at exactly 100% needs no tap.
    static let boost = SliderScale(range: 0...2, step: 0.05, detents: [0, 1], snapPoint: 1)
    static let balance = SliderScale(range: -1...1, step: 0.1, detents: [0], snapPoint: 0)

    var range: ClosedRange<Float>
    /// Change for one arrow key press or VoiceOver adjustment.
    var step: Float
    /// Values that give haptic feedback when reached or crossed.
    var detents: [Float]
    /// A value that attracts the knob while dragging.
    var snapPoint: Float?

    /// Share of the range on each side of `snapPoint` that snaps.
    private static let snapDistance: Float = 0.02

    private var span: Float { range.upperBound - range.lowerBound }

    func clamped(_ value: Float) -> Float {
        guard value.isFinite else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    func fraction(of value: Float) -> Float {
        (clamped(value) - range.lowerBound) / span
    }

    func value(atFraction fraction: Float) -> Float {
        clamped(range.lowerBound + fraction * span)
    }

    func snapped(_ value: Float) -> Float {
        guard let snapPoint, abs(value - snapPoint) <= span * Self.snapDistance else { return clamped(value) }
        return snapPoint
    }

    /// Moves to the next multiple of `step`, so repeated presses land on round numbers.
    func stepped(_ value: Float, by count: Int) -> Float {
        let position = clamped(value) / step
        // Tolerance keeps 0.15 / 0.05 = 3.0000002 from counting as "past 3".
        let base = count > 0 ? (position + 0.001).rounded(.down) : (position - 0.001).rounded(.up)
        return clamped((base + Float(count)) * step)
    }

    func reachesDetent(from old: Float, to new: Float) -> Bool {
        detents.contains { (old < $0 && new >= $0) || (old > $0 && new <= $0) }
    }
}

/// Maps between a horizontal position and a fraction for a capsule with a round knob.
struct SliderTrack: Equatable, Sendable {
    var width: Double
    /// The knob is a circle as tall as the track.
    var height: Double

    private var travel: Double { max(width - height, 1) }

    func knobCenter(at fraction: Float) -> Double {
        height / 2 + Double(fraction) * travel
    }

    func fraction(at x: Double) -> Float {
        Float(min(max((x - height / 2) / travel, 0), 1))
    }

    /// Distance from the knob's centre when the press lands on it, so the knob does not jump.
    func grabOffset(at x: Double, fraction: Float) -> Double {
        let offset = x - knobCenter(at: fraction)
        return abs(offset) <= height / 2 ? offset : 0
    }
}
