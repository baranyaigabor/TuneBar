import Testing

@Suite struct ScrollTargetTests {
    /// A device with 16 volume steps rounds a single scroll step away.
    @Test func smallStepsAddUpOnACoarseDevice() {
        var target = ScrollTarget()
        var volume: Float = 0.5
        for event in 0..<100 {
            let wanted = target.moved(by: 0.004, from: volume, in: .volume, at: Double(event) / 60)
            volume = (wanted * 16).rounded() / 16
        }
        #expect(volume > 0.85)
    }

    @Test func aPauseStartsFromTheRealValue() {
        var target = ScrollTarget()
        _ = target.moved(by: 0.3, from: 0.5, in: .volume, at: 10)
        #expect(target.moved(by: 0.1, from: 0.2, in: .volume, at: 12) == Float(0.2) + 0.1)
    }
}

@Suite struct SliderScaleTests {
    @Test func boostPutsFullVolumeInTheMiddle() {
        #expect(SliderScale.boost.fraction(of: 1) == 0.5)
        #expect(SliderScale.boost.value(atFraction: 1) == 2)
        #expect(SliderScale.balance.value(atFraction: 0.5) == 0)
    }

    @Test(arguments: [Float.nan, .infinity, -3])
    func badValuesStayInRange(value: Float) {
        #expect(SliderScale.volume.fraction(of: value) == 0)
    }

    @Test func dragSnapsOnlyNearTheSnapPoint() {
        #expect(SliderScale.boost.snapped(1.03) == 1)
        #expect(SliderScale.boost.snapped(1.1) == 1.1)
        #expect(SliderScale.balance.snapped(-0.03) == 0)
        #expect(SliderScale.volume.snapped(0.99) == 0.99)
    }

    @Test func steppingLandsOnRoundValues() {
        let scale = SliderScale.volume
        #expect(abs(scale.stepped(0.62, by: 1) - 0.65) < 0.0001)
        #expect(abs(scale.stepped(0.62, by: -1) - 0.6) < 0.0001)
        #expect(scale.stepped(0, by: -1) == 0)
        #expect(scale.stepped(1, by: 1) == 1)
    }

    @Test(arguments: [SliderScale.volume, .boost, .balance])
    func steppingCrossesTheWholeRange(scale: SliderScale) {
        let steps = Int(((scale.range.upperBound - scale.range.lowerBound) / scale.step).rounded())
        let up = (0..<steps).reduce(scale.range.lowerBound) { value, _ in scale.stepped(value, by: 1) }
        let down = (0..<steps).reduce(scale.range.upperBound) { value, _ in scale.stepped(value, by: -1) }
        #expect(abs(up - scale.range.upperBound) < 0.0001)
        #expect(abs(down - scale.range.lowerBound) < 0.0001)
    }

    @Test func detentsFireOnArrivalAndCrossingButNotOnLeaving() {
        let scale = SliderScale.boost
        #expect(scale.reachesDetent(from: 0.9, to: 1))
        #expect(scale.reachesDetent(from: 1.2, to: 0.8))
        #expect(scale.reachesDetent(from: 0.1, to: 0))
        #expect(!scale.reachesDetent(from: 1, to: 1.1))
        #expect(!scale.reachesDetent(from: 0.5, to: 0.6))
    }

    @Test func trackKeepsTheKnobInsideTheCapsule() {
        let track = SliderTrack(width: 224, height: 24)
        #expect(track.knobCenter(at: 0) == 12)
        #expect(track.knobCenter(at: 1) == 212)
        #expect(track.fraction(at: 112) == 0.5)
        #expect(track.fraction(at: -40) == 0)
        #expect(track.fraction(at: 900) == 1)
    }

    @Test func grabbingTheKnobKeepsItsOffset() {
        let track = SliderTrack(width: 224, height: 24)
        #expect(track.grabOffset(at: 117, fraction: 0.5) == 5)
        #expect(track.grabOffset(at: 180, fraction: 0.5) == 0)
    }
}
