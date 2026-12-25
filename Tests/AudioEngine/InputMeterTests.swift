import CoreAudio
import Foundation
import Testing

@MainActor
private final class FakeCapture: InputCapturing {
    var isPermitted: Bool?
    var measured = InputLevel(peak: 0.5, rms: 0.25)
    var log: [String] = []
    var isWaiting = false
    var completion: (@MainActor () -> Void)?

    init(isPermitted: Bool?) { self.isPermitted = isPermitted }
    func requestPermission(_ completion: @escaping @MainActor () -> Void) { self.completion = completion }
    func start() { log.append("start") }
    func stop() { log.append("stop") }
    func takeLevel() -> InputLevel { measured }
}

@MainActor
@Suite struct InputMeterTests {
    private func wait(until condition: () -> Bool) async {
        for _ in 0..<1_000 where !condition() { try? await Task.sleep(for: .milliseconds(2)) }
    }

    @Test func measuresOnlyBetweenStartAndStop() async {
        let capture = FakeCapture(isPermitted: true)
        let meter = InputMeterManager(capture: capture, interval: .milliseconds(1))
        #expect(capture.log.isEmpty)
        meter.start()
        meter.start()
        await wait { meter.level != .silent }
        #expect(meter.level == InputLevel(peak: 0.5, rms: 0.25))
        meter.stop()
        meter.stop()
        #expect(meter.level == .silent)
        #expect(capture.log == ["start", "stop"])
        try? await Task.sleep(for: .milliseconds(20))
        #expect(meter.level == .silent)
    }

    @Test func waitsForPermission() {
        let capture = FakeCapture(isPermitted: nil)
        let meter = InputMeterManager(capture: capture)
        meter.start()
        #expect(capture.log.isEmpty)
        capture.isPermitted = true
        capture.completion?()
        #expect(capture.log == ["start"])
    }

    @Test func doesNotStartIfThePopoverClosedMeanwhile() {
        let capture = FakeCapture(isPermitted: nil)
        let meter = InputMeterManager(capture: capture)
        meter.start()
        meter.stop()
        capture.isPermitted = true
        capture.completion?()
        #expect(capture.log.isEmpty)
    }

    @Test func staysSilentWhenDenied() {
        let capture = FakeCapture(isPermitted: false)
        let meter = InputMeterManager(capture: capture)
        meter.start()
        #expect(capture.log.isEmpty && capture.completion == nil)
        #expect(meter.status == .denied)
        meter.stop()
        #expect(meter.status == .off)
    }

    @Test func saysWhenItWaitsForABluetoothMicrophone() async {
        let capture = FakeCapture(isPermitted: true)
        capture.isWaiting = true
        let meter = InputMeterManager(capture: capture, interval: .milliseconds(1))
        meter.start()
        #expect(meter.status == .waiting)
        capture.isWaiting = false
        await wait { meter.status == .measuring }
        #expect(meter.status == .measuring)
        meter.stop()
    }

    @Test func levelsRiseAtOnceFallSlowlyAndStayInRange() {
        let loud = InputMeterManager.smoothed(.silent, toward: InputLevel(peak: 3, rms: .nan))
        #expect(loud == InputLevel(peak: 1, rms: 0))
        #expect(InputMeterManager.smoothed(loud, toward: .silent).peak == 0.8)
        var level = loud
        for _ in 0..<40 { level = InputMeterManager.smoothed(level, toward: .silent) }
        #expect(level == .silent)
    }

    @Test func bluetoothMicrophonesAreNotOpenedForTheMeterAlone() {
        #expect(!CoreAudioInputCapture.mayOpen(transport: .bluetooth, isInUse: false))
        #expect(CoreAudioInputCapture.mayOpen(transport: .bluetooth, isInUse: true))
        #expect(CoreAudioInputCapture.mayOpen(transport: .usb, isInUse: false))
    }

    @Test(arguments: [[2], [1, 1]])
    func accumulatorKeepsTheLoudestChannelUntilTaken(layout: [Int]) {
        let accumulator = LevelAccumulator()
        let loud = TestBuffers(layout: layout, frames: 64)
        loud.fill(1) { $0 % 2 == 0 ? 0.5 : -0.5 }
        let quiet = TestBuffers(layout: layout, frames: 64, fill: 0.1)
        withExtendedLifetime((loud, quiet)) {
            accumulator.record(loud.list.unsafePointer)
            accumulator.record(quiet.list.unsafePointer)
        }
        #expect(accumulator.take() == InputLevel(peak: 0.5, rms: 0.5))
        #expect(accumulator.take() == .silent)
    }

    @Test func measuringDoesNotAllocate() {
        let accumulator = LevelAccumulator()
        let buffers = TestBuffers(layout: [2], frames: 512, fill: 0.3)
        let list = buffers.list.unsafePointer
        let allocations = AllocationCounter.count {
            var index = 0
            while index < 2_000 {
                accumulator.record(list)
                _ = accumulator.take()
                index += 1
            }
        }
        withExtendedLifetime(buffers) {}
        #expect(allocations == 0)
    }
}
