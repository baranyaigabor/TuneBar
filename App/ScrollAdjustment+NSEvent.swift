import AppKit

extension ScrollAdjustment {
    init(_ event: NSEvent) {
        self.init(
            deltaX: event.scrollingDeltaX,
            deltaY: event.scrollingDeltaY,
            isPrecise: event.hasPreciseScrollingDeltas,
            isNatural: event.isDirectionInvertedFromDevice
        )
    }
}
