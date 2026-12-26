import CoreGraphics
import Testing

/// Compared with a recording of the system's Sound panel on macOS 27.
@Suite struct PanelMotionTests {
    /// Seconds since the click, and the part of the way that the panel still had to go back.
    @Test(arguments: [
        (0.022, 0.902), (0.047, 0.661), (0.064, 0.5), (0.097, 0.284), (0.122, 0.178), (0.164, 0.085), (0.205, 0.033), (0.247, 0.014)
    ])
    func movesLikeTheSystemPanel(time: Double, left: CGFloat) {
        #expect(abs(PanelMotion.morph.remaining(after: time) - left) < 0.03)
    }

    @Test(arguments: [PanelMotion.morph, .fade])
    func startsAtTheStartAndArrives(motion: PanelMotion) {
        #expect(motion.remaining(after: -1) == 1)
        #expect(motion.remaining(after: 0) == 1)
        #expect(motion.remaining(after: motion.duration) < 0.001)
    }
}
