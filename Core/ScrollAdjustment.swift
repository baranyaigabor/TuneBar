import Foundation

/// Turns a scroll event into a change in volume. Up and right always mean louder,
/// whichever way the "Natural scrolling" setting points.
struct ScrollAdjustment: Equatable, Sendable {
    var deltaX: Double
    var deltaY: Double
    /// True for trackpads and Magic Mouse, false for a wheel that moves in notches.
    var isPrecise: Bool
    var isNatural: Bool

    var isHorizontal: Bool { abs(deltaX) > abs(deltaY) }

    /// Share of the slider's range to add.
    var fraction: Float {
        let delta = isHorizontal
            ? (isNatural ? deltaX : -deltaX)
            : (isNatural ? -deltaY : deltaY)
        return Float(delta) * (isPrecise ? 0.004 : 0.02)
    }
}

/// Adds up small scroll steps. A device with coarse volume steps rounds each one away, so starting
/// from its reported volume every time would never get anywhere.
struct ScrollTarget: Equatable, Sendable {
    /// A longer pause starts again from the real value.
    private static let pause: TimeInterval = 0.4

    private var value: Float?
    private var lastTime: TimeInterval = 0

    mutating func moved(by change: Float, from current: Float, in scale: SliderScale, at time: TimeInterval) -> Float {
        let start = time - lastTime < Self.pause ? value ?? current : current
        let next = scale.clamped(start + change)
        (value, lastTime) = (next, time)
        return next
    }
}
