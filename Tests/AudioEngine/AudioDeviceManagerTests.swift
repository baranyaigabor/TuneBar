import Testing

@MainActor
final class FakeDeviceHardware: DeviceHardware {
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
    /// Inputs with controls of their own; the others share `controls`.
    var ownInputs: [String: Controls] = [:]
    /// Events in the order they reached the hardware.
    var log: [String] = []
    /// The driver reports the old volume until `catchUp`.
    var isSlow = false
    private var pendingVolume: Float?
    func catchUp() {
        isSlow = false
        if let pendingVolume { controls[.input]?.volume = pendingVolume }
        handler?(.controlsChanged(.input))
    }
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
        log.append("default \(direction) \(uid)")
        takeOver(uid, direction)
        if direction == .input, let rivalInput { takeOver(rivalInput, direction) }
    }
    private func state(_ uid: String, _ direction: AudioDirection) -> Controls? {
        direction == .input ? ownInputs[uid] ?? controls[.input] : controls[direction]
    }
    private func change(_ uid: String, _ direction: AudioDirection, _ change: (inout Controls) -> Void) {
        if direction == .input, ownInputs[uid] != nil { change(&ownInputs[uid]!) } else { change(&controls[direction]!) }
        if defaults[direction] == uid { handler?(.controlsChanged(direction)) }
    }
    func volume(of uid: String, _ direction: AudioDirection) -> Float? { state(uid, direction)?.volume }
    func canSetVolume(of uid: String, _ direction: AudioDirection) -> Bool { volume(of: uid, direction) != nil }
    func setVolume(_ volume: Float, of uid: String, _ direction: AudioDirection) {
        if isSlow {
            pendingVolume = volume
            handler?(.controlsChanged(direction))
        } else {
            change(uid, direction) { $0.volume = volume }
        }
    }
    func isMuted(_ uid: String, _ direction: AudioDirection) -> Bool? { state(uid, direction)?.isMuted }
    func setMuted(_ muted: Bool, _ uid: String, _ direction: AudioDirection) {
        log.append("\(muted ? "mute" : "unmute") \(uid)")
        change(uid, direction) { $0.isMuted = muted }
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
        #expect(!manager.isOutputMuted && !manager.canMuteOutput && manager.canMuteInput)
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

    // MARK: Mute that has to survive

    private func muteThroughVolume(_ store: MutedVolumeStore) -> AudioDeviceManager {
        hardware.controls[.input] = .init(volume: 0.6, isMuted: nil)
        let manager = AudioDeviceManager(hardware: hardware, mutedVolumes: store)
        manager.start()
        manager.setInputMuted(true)
        return manager
    }

    @Test func quittingWhileMutedGivesTheGainBack() {
        let store = MutedVolumeStore.inMemory()
        let manager = muteThroughVolume(store)
        #expect(hardware.controls[.input]?.volume == 0)
        manager.stop()
        #expect(hardware.controls[.input]?.volume == 0.6)
        let left = store.load().values.flatMap(\.keys)
        #expect(left == [])
    }

    @Test func aCrashWhileMutedCanStillBeUndone() {
        let store = MutedVolumeStore.inMemory()
        _ = muteThroughVolume(store)
        let next = AudioDeviceManager(hardware: hardware, mutedVolumes: store)
        next.start()
        #expect(next.isInputMuted && next.inputGain == 0.6)
        next.setInputMuted(false)
        #expect(hardware.controls[.input]?.volume == 0.6)
    }

    @Test func aSlowDriverDoesNotEndTheMute() {
        hardware.controls[.input] = .init(volume: 0.6, isMuted: nil)
        let manager = makeManager()
        manager.start()
        hardware.isSlow = true
        manager.setInputMuted(true)
        #expect(manager.isInputMuted)
        hardware.catchUp()
        #expect(manager.isInputMuted)
        manager.setInputMuted(false)
        #expect(hardware.controls[.input]?.volume == 0.6)
    }

    private func startMuted() -> AudioDeviceManager {
        hardware.ownInputs = ["mic": .init(), "airpods": .init(), "usb": .init()]
        let manager = makeManager()
        manager.start()
        manager.setInputMuted(true)
        hardware.log = []
        return manager
    }

    @Test func autoSwitchMutesTheNewMicrophoneBeforeUsingIt() {
        let manager = startMuted()
        manager.isAutoSwitchEnabled = true
        hardware.connect(FakeDeviceHardware.airpods)
        #expect(manager.defaultInputUID == "airpods" && manager.isInputMuted)
        let mute = hardware.log.firstIndex(of: "mute airpods")
        let change = hardware.log.firstIndex(of: "default input airpods") ?? hardware.log.count
        #expect(mute.map { $0 < change } == true)
    }

    @Test func aSwitchByMacOSKeepsTheMuteToo() {
        let manager = startMuted()
        hardware.connect(FakeDeviceHardware.airpods)
        hardware.takeOver("airpods", .input)
        #expect(manager.defaultInputUID == "airpods" && manager.isInputMuted)
        #expect(hardware.ownInputs["airpods"]?.isMuted == true)
    }

    @Test func micLockTakingOverLeavesTheOtherMicrophoneAlone() {
        let manager = startMuted()
        manager.micLock = MicLockConfiguration(isEnabled: true, inputUID: "mic")
        hardware.connect(FakeDeviceHardware.airpods)
        hardware.takeOver("airpods", .input)
        #expect(manager.defaultInputUID == "mic" && manager.isInputMuted)
        #expect(hardware.ownInputs["airpods"]?.isMuted == false)
    }

    @Test func anUnmutedMicrophoneStaysUnmuted() {
        let manager = startMuted()
        manager.setInputMuted(false)
        manager.isAutoSwitchEnabled = true
        hardware.connect(FakeDeviceHardware.airpods)
        #expect(manager.defaultInputUID == "airpods" && !manager.isInputMuted)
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
