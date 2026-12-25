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
