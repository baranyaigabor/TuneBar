import Testing

@MainActor
private final class FakeDeviceHardware: DeviceHardware {
    struct Controls {
        var volume: Float? = 0.5
        var isMuted: Bool? = false
    }

    static let speakers = AudioDevice(uid: "speakers", name: "Speakers", transport: .builtIn, hasOutput: true, hasInput: false)
    static let mic = AudioDevice(uid: "mic", name: "Microphone", transport: .builtIn, hasOutput: false, hasInput: true)
    static let airpods = AudioDevice(uid: "airpods", name: "AirPods", transport: .bluetooth, hasOutput: true, hasInput: true)
    static let usbMic = AudioDevice(uid: "usb", name: "USB", transport: .usb, hasOutput: false, hasInput: true)

    var list = [speakers, mic]
    var defaults: [AudioDirection: String] = [.output: "speakers", .input: "mic"]
    var controls: [AudioDirection: Controls] = [.output: Controls(), .input: Controls()]
    /// Every change of a default device that TuneBar made.
    var switches: [String] = []
    /// Another app that takes the input back each time.
    var rivalInput: String?
    var watched: [AudioDirection: String] = [:]
    private var handler: ((DeviceHardwareEvent) -> Void)?

    func devices() -> [AudioDevice] { list }
    func defaultUID(_ direction: AudioDirection) -> String? { defaults[direction] }
    func setDefault(_ uid: String, _ direction: AudioDirection) {
        switches.append(uid)
        takeOver(uid, direction)
        if direction == .input, let rivalInput { takeOver(rivalInput, direction) }
    }
    func volume(of uid: String, _ direction: AudioDirection) -> Float? { controls[direction]?.volume }
    func canSetVolume(of uid: String, _ direction: AudioDirection) -> Bool { controls[direction]?.volume != nil }
    func setVolume(_ volume: Float, of uid: String, _ direction: AudioDirection) {
        controls[direction]?.volume = volume
        handler?(.controlsChanged(direction))
    }
    func isMuted(_ uid: String, _ direction: AudioDirection) -> Bool? { controls[direction]?.isMuted }
    func setMuted(_ muted: Bool, _ uid: String, _ direction: AudioDirection) {
        controls[direction]?.isMuted = muted
        handler?(.controlsChanged(direction))
    }
    func startObserving(_ handler: @escaping (DeviceHardwareEvent) -> Void) { self.handler = handler }
    func watchControls(of uid: String?, _ direction: AudioDirection) { watched[direction] = uid }
    func stopObserving() { handler = nil }

    /// Something other than TuneBar changes the default device.
    func takeOver(_ uid: String, _ direction: AudioDirection) {
        guard defaults[direction] != uid else { return }
        defaults[direction] = uid
        handler?(.defaultChanged(direction))
    }
    func connect(_ device: AudioDevice) {
        list.append(device)
        handler?(.devicesChanged)
    }
    func disconnect(_ uid: String) {
        list.removeAll { $0.uid == uid }
        handler?(.devicesChanged)
    }
    func send(_ event: DeviceHardwareEvent) { handler?(event) }
}

// Every expectation follows its event directly: decisions are made within the notification, not later.
@MainActor
@Suite struct AudioDeviceManagerTests {
    private let hardware = FakeDeviceHardware()

    private func makeManager(settleTime: Duration = .seconds(60)) -> AudioDeviceManager {
        let manager = AudioDeviceManager(hardware: hardware, settleTime: settleTime)
        manager.priorities = DevicePriorities(outputs: ["airpods", "speakers"], inputs: ["airpods", "usb", "mic"])
        return manager
    }

    // MARK: Auto-Switch

    @Test func connectingAndDisconnectingFollowsThePriorities() {
        let manager = makeManager()
        manager.isAutoSwitchEnabled = true
        manager.start()
        #expect(hardware.switches.isEmpty)
        hardware.connect(FakeDeviceHardware.airpods)
        #expect(manager.defaultOutputUID == "airpods" && manager.defaultInputUID == "airpods")
        hardware.disconnect("airpods")
        #expect(manager.defaultOutputUID == "speakers" && manager.defaultInputUID == "mic")
    }

    @Test func overridesTheChoiceMacOSMakesRightAfterConnecting() {
        let manager = makeManager()
        manager.priorities.outputs = ["speakers", "airpods"]
        manager.isAutoSwitchEnabled = true
        manager.start()
        hardware.connect(FakeDeviceHardware.airpods)
        hardware.takeOver("airpods", .output)
        #expect(manager.defaultOutputUID == "speakers")
    }

    @Test func aManualChoiceHoldsUntilTheNextConnection() {
        let manager = makeManager()
        manager.isAutoSwitchEnabled = true
        manager.start()
        hardware.connect(FakeDeviceHardware.airpods)
        manager.selectOutput(uid: "speakers")
        #expect(manager.defaultOutputUID == "speakers")
        // A microphone does not affect the output choice.
        hardware.connect(FakeDeviceHardware.usbMic)
        #expect(manager.defaultOutputUID == "speakers")
        // Editing the list does not switch either.
        manager.priorities.outputs = ["airpods"]
        #expect(manager.defaultOutputUID == "speakers")
        hardware.disconnect("airpods")
        hardware.connect(FakeDeviceHardware.airpods)
        #expect(manager.defaultOutputUID == "airpods")
    }

    @Test func outsideTheSettlingTimeOtherChoicesStand() {
        let manager = makeManager(settleTime: .zero)
        manager.isAutoSwitchEnabled = true
        manager.start()
        hardware.connect(FakeDeviceHardware.airpods)
        hardware.takeOver("speakers", .output)
        #expect(manager.defaultOutputUID == "speakers")
    }

    @Test func autoSwitchOffNeverSwitches() {
        let manager = makeManager()
        manager.start()
        hardware.connect(FakeDeviceHardware.airpods)
        #expect(hardware.switches.isEmpty)
        #expect(manager.devices.count == 3)
    }

    // MARK: Mic Lock

    @Test func theLockedInputComesBackAtOnce() {
        let manager = makeManager()
        manager.start()
        manager.micLock = MicLockConfiguration(isEnabled: true)
        hardware.connect(FakeDeviceHardware.airpods)
        hardware.takeOver("airpods", .input)
        #expect(manager.defaultInputUID == "mic")
        #expect(hardware.switches == ["mic"])
    }

    @Test func turningTheLockOnAppliesItAndStartDoesToo() {
        hardware.list.append(FakeDeviceHardware.usbMic)
        let manager = makeManager()
        manager.micLock = MicLockConfiguration(isEnabled: true, inputUID: "usb")
        #expect(hardware.switches.isEmpty)
        manager.start()
        #expect(manager.defaultInputUID == "usb")
        manager.micLock.inputUID = nil
        #expect(manager.defaultInputUID == "mic")
    }

    @Test func theLockBeatsPrioritiesAndSelection() {
        let manager = makeManager()
        manager.isAutoSwitchEnabled = true
        manager.micLock.isEnabled = true
        manager.start()
        hardware.connect(FakeDeviceHardware.airpods)
        #expect(manager.defaultInputUID == "mic" && manager.defaultOutputUID == "airpods")
        manager.selectInput(uid: "airpods")
        #expect(manager.defaultInputUID == "mic")
        manager.micLock.isEnabled = false
        manager.selectInput(uid: "airpods")
        #expect(manager.defaultInputUID == "airpods")
    }

    @Test func aLockedMicrophoneThatReturnsIsUsedAgain() {
        hardware.list.append(FakeDeviceHardware.usbMic)
        let manager = makeManager()
        manager.micLock = MicLockConfiguration(isEnabled: true, inputUID: "usb")
        manager.start()
        hardware.disconnect("usb")
        #expect(manager.defaultInputUID == "mic")
        hardware.connect(FakeDeviceHardware.usbMic)
        #expect(manager.defaultInputUID == "usb")
    }

    @Test func fightingAnotherAppIsLimited() {
        hardware.list.append(FakeDeviceHardware.airpods)
        hardware.rivalInput = "airpods"
        let manager = makeManager()
        manager.start()
        manager.micLock.isEnabled = true
        hardware.takeOver("airpods", .input)
        #expect(hardware.switches.count == CorrectionLimiter.limit)
        manager.stop()
    }

    // MARK: Volume and mute

    @Test func showsAndFollowsTheDefaultDevice() {
        let manager = makeManager()
        manager.start()
        #expect(hardware.watched == [.output: "speakers", .input: "mic"])
        #expect(manager.outputVolume == 0.5 && manager.canSetOutputVolume && !manager.isOutputMuted)
        hardware.controls[.output] = .init(volume: 0.8, isMuted: true)
        hardware.send(.controlsChanged(.output))
        #expect(manager.outputVolume == 0.8 && manager.isOutputMuted)
        hardware.controls[.output] = .init(volume: nil, isMuted: nil)
        hardware.connect(FakeDeviceHardware.airpods)
        hardware.takeOver("airpods", .output)
        #expect(!manager.canSetOutputVolume && !manager.isOutputMuted && manager.outputVolume == 1)
        #expect(hardware.watched[.output] == "airpods")
        manager.setOutputVolume(0.3)
        manager.setOutputMuted(true)
        #expect(!manager.isOutputMuted)
    }

    @Test func deviceRoundingDoesNotMoveTheSlider() {
        let manager = makeManager()
        manager.start()
        manager.setOutputVolume(0.333)
        hardware.controls[.output]?.volume = 0.3375
        hardware.send(.controlsChanged(.output))
        #expect(manager.outputVolume == 0.333)
    }

    @Test func raisingTheOutputUnmutesItButTheMicrophoneStaysMuted() {
        let manager = makeManager()
        manager.start()
        manager.setOutputMuted(true)
        manager.setInputMuted(true)
        #expect(manager.isOutputMuted && manager.isInputMuted)
        manager.setOutputVolume(0.6)
        manager.setInputGain(0.6)
        #expect(!manager.isOutputMuted && manager.isInputMuted)
        manager.setOutputVolume(.nan)
        #expect(manager.outputVolume == 0.6)
        manager.setOutputVolume(4)
        #expect(manager.outputVolume == 1)
    }

    @Test func aDeviceWithoutMuteIsMutedThroughItsVolume() {
        hardware.controls[.input]?.isMuted = nil
        let manager = makeManager()
        manager.start()
        manager.setInputMuted(true)
        manager.setInputMuted(true)
        #expect(manager.isInputMuted && manager.inputGain == 0.5 && hardware.controls[.input]?.volume == 0)
        manager.setInputGain(0.7)
        #expect(manager.isInputMuted && hardware.controls[.input]?.volume == 0)
        manager.setInputMuted(false)
        #expect(!manager.isInputMuted && hardware.controls[.input]?.volume == 0.7)
        // Turned up in System Settings while muted.
        manager.setInputMuted(true)
        hardware.setVolume(0.4, of: "mic", .input)
        #expect(!manager.isInputMuted && manager.inputGain == 0.4)
    }

    @Test func nothingHappensAfterStop() {
        let manager = makeManager()
        manager.micLock.isEnabled = true
        manager.start()
        manager.stop()
        hardware.connect(FakeDeviceHardware.airpods)
        hardware.takeOver("airpods", .input)
        #expect(hardware.switches.isEmpty)
    }
}
