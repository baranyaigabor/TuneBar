import Testing

@Suite struct DevicePolicyTests {
    private let speakers = AudioDevice(uid: "speakers", name: "Speakers", transport: .builtIn, hasOutput: true, hasInput: false)
    private let mic = AudioDevice(uid: "mic", name: "Microphone", transport: .builtIn, hasOutput: false, hasInput: true)
    private let headset = AudioDevice(uid: "airpods", name: "AirPods", transport: .bluetooth, hasOutput: true, hasInput: true)
    private let usb = AudioDevice(uid: "usb", name: "USB", transport: .usb, hasOutput: false, hasInput: true)

    @Test func highestConnectedPriorityWins() {
        let priorities = ["gone", "airpods", "speakers"]
        #expect(DevicePolicy.preferred(priorities, among: [speakers, mic, headset], .output) == "airpods")
        #expect(DevicePolicy.preferred(priorities, among: [speakers, mic], .output) == "speakers")
        #expect(DevicePolicy.preferred(["gone"], among: [speakers], .output) == nil)
        #expect(DevicePolicy.preferred([], among: [speakers], .output) == nil)
    }

    @Test func aDeviceWithoutTheRightDirectionIsSkipped() {
        #expect(DevicePolicy.preferred(["usb", "speakers"], among: [usb, speakers], .output) == "speakers")
        #expect(DevicePolicy.preferred(["speakers", "mic"], among: [speakers, mic], .input) == "mic")
    }

    @Test func micLockHoldsTheChosenInputOrTheBuiltInOne() {
        let connected = [headset, speakers, mic, usb]
        #expect(DevicePolicy.lockedInput(.init(isEnabled: false, inputUID: "usb"), among: connected) == nil)
        #expect(DevicePolicy.lockedInput(.init(isEnabled: true, inputUID: "usb"), among: connected) == "usb")
        #expect(DevicePolicy.lockedInput(.init(isEnabled: true), among: connected) == "mic")
        #expect(DevicePolicy.lockedInput(.init(isEnabled: true, inputUID: "usb"), among: [headset, mic]) == "mic")
        #expect(DevicePolicy.lockedInput(.init(isEnabled: true), among: [headset]) == nil)
        // A Mac without a built-in microphone.
        #expect(DevicePolicy.lockedInput(.init(isEnabled: true), among: [headset, usb]) == "usb")
    }

    @Test func channelVolumesKeepTheirBalance() {
        #expect(DevicePolicy.channelVolumes([0.5, 0.25], settingLoudestTo: 1) == [1, 0.5])
        #expect(DevicePolicy.channelVolumes([0, 0], settingLoudestTo: 0.4) == [0.4, 0.4])
        #expect(DevicePolicy.channelVolumes([0.5, 0.5], settingLoudestTo: 7) == [1, 1])
    }

    @Test func limiterAllowsABurstThenPauses() {
        var limiter = CorrectionLimiter()
        let start = ContinuousClock.now
        let burst = (0...CorrectionLimiter.limit).map { _ in limiter.allow(at: start) }
        #expect(burst == Array(repeating: true, count: CorrectionLimiter.limit) + [false])
        let later = limiter.allow(at: start + CorrectionLimiter.window)
        #expect(later)
    }
}
