import Foundation
import Observation

/// Devices, master volume and microphone gain, plus the rules that choose the default devices.
@MainActor @Observable
final class AudioDeviceManager: AudioDeviceControlling {
    private(set) var devices: [AudioDevice] = []
    private(set) var defaultOutputUID: String?
    private(set) var defaultInputUID: String?

    private(set) var outputVolume: Float = 0
    private(set) var isOutputMuted = false
    private(set) var canSetOutputVolume = false
    private(set) var inputGain: Float = 0
    private(set) var isInputMuted = false
    private(set) var canSetInputGain = false

    var priorities = DevicePriorities()
    var isAutoSwitchEnabled = false
    var micLock = MicLockConfiguration() {
        didSet { if micLock != oldValue { enforce(.input) } }
    }

    @ObservationIgnored private let hardware: any DeviceHardware
    @ObservationIgnored private let settleTime: Duration
    @ObservationIgnored private var isRunning = false
    /// macOS makes its own choice shortly after a device comes or goes. Until this moment priorities win over it.
    @ObservationIgnored private var settlingUntil: [AudioDirection: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var limiters: [AudioDirection: CorrectionLimiter] = [:]
    @ObservationIgnored private var delayedCorrections: [AudioDirection: Task<Void, Never>] = [:]
    /// Volumes to restore, for devices muted by turning their volume to zero.
    @ObservationIgnored private var volumesBeforeMute: [AudioDirection: [String: Float]] = [:]

    convenience init() { self.init(hardware: CoreAudioDeviceHardware()) }

    init(hardware: any DeviceHardware, settleTime: Duration = .seconds(2)) {
        self.hardware = hardware
        self.settleTime = settleTime
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        hardware.startObserving { [weak self] event in self?.handle(event) }
        devices = hardware.devices()
        for direction in AudioDirection.allCases { refreshDefault(direction, force: true) }
        enforce(.input)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        hardware.stopObserving()
        delayedCorrections.values.forEach { $0.cancel() }
        delayedCorrections = [:]
        settlingUntil = [:]
    }

    // MARK: Choosing devices

    func selectOutput(uid: String) { select(uid, .output) }

    /// Mic Lock wins: while it is on, a different input is not selected.
    func selectInput(uid: String) {
        if let locked = DevicePolicy.lockedInput(micLock, among: devices), locked != uid { return }
        select(uid, .input)
    }

    private func select(_ uid: String, _ direction: AudioDirection) {
        settlingUntil[direction] = nil
        hardware.setDefault(uid, direction)
        refreshDefault(direction)
    }

    private func handle(_ event: DeviceHardwareEvent) {
        guard isRunning else { return }
        switch event {
        case .devicesChanged:
            refreshDevices()
        case .defaultChanged(let direction):
            refreshDefault(direction)
            enforce(direction)
        case .controlsChanged(let direction):
            refreshControls(direction, isSameDevice: true)
        case .restarted:
            refreshDevices()
            for direction in AudioDirection.allCases { refreshDefault(direction, force: true) }
            enforce(.input)
        }
    }

    private func refreshDevices() {
        let previous = devices
        let current = hardware.devices()
        guard current != previous else { return }
        devices = current
        for direction in AudioDirection.allCases {
            // A new microphone is no reason to override the output the user picked, and vice versa.
            let before = Set(previous.filter(direction.matches).map(\.uid))
            let after = Set(current.filter(direction.matches).map(\.uid))
            if before != after { settlingUntil[direction] = .now + settleTime }
            refreshDefault(direction)
            enforce(direction)
        }
    }

    private func desired(_ direction: AudioDirection) -> String? {
        if direction == .input, let locked = DevicePolicy.lockedInput(micLock, among: devices) { return locked }
        guard isAutoSwitchEnabled, let end = settlingUntil[direction], .now < end else { return nil }
        let list = direction == .output ? priorities.outputs : priorities.inputs
        return DevicePolicy.preferred(list, among: devices, direction)
    }

    /// Our own change comes back as an event too; by then the device already is the desired one.
    private func enforce(_ direction: AudioDirection) {
        guard isRunning, let wanted = desired(direction), wanted != defaultUID(direction) else { return }
        guard limiters[direction, default: CorrectionLimiter()].allow() else {
            correctLater(direction)
            return
        }
        hardware.setDefault(wanted, direction)
        refreshDefault(direction)
    }

    private func correctLater(_ direction: AudioDirection) {
        guard delayedCorrections[direction] == nil else { return }
        delayedCorrections[direction] = Task { [weak self] in
            try? await Task.sleep(for: CorrectionLimiter.window)
            guard !Task.isCancelled, let self else { return }
            delayedCorrections[direction] = nil
            enforce(direction)
        }
    }

    private func defaultUID(_ direction: AudioDirection) -> String? {
        direction == .output ? defaultOutputUID : defaultInputUID
    }

    /// - Parameter force: Renews the listeners even if the device is the same.
    private func refreshDefault(_ direction: AudioDirection, force: Bool = false) {
        let uid = hardware.defaultUID(direction)
        let isSame = uid == defaultUID(direction)
        if !isSame {
            if direction == .output { defaultOutputUID = uid } else { defaultInputUID = uid }
        }
        if !isSame || force { hardware.watchControls(of: uid, direction) }
        refreshControls(direction, isSameDevice: isSame)
    }

    // MARK: Volume and mute

    func setOutputVolume(_ volume: Float) { setVolume(volume, .output) }
    func setInputGain(_ gain: Float) { setVolume(gain, .input) }
    func setOutputMuted(_ muted: Bool) { setMuted(muted, .output) }
    func setInputMuted(_ muted: Bool) { setMuted(muted, .input) }

    private func setVolume(_ volume: Float, _ direction: AudioDirection) {
        guard volume.isFinite, let uid = defaultUID(direction), hardware.canSetVolume(of: uid, direction) else { return }
        let volume = min(max(volume, 0), 1)
        if volumesBeforeMute[direction]?[uid] != nil, direction == .input || volume == 0 {
            // Moving the slider never opens a muted microphone; it only sets what unmuting returns to.
            if volume > 0 { volumesBeforeMute[direction]?[uid] = volume }
        } else {
            volumesBeforeMute[direction]?[uid] = nil
            hardware.setVolume(volume, of: uid, direction)
            // The output behaves like the volume keys: turning it up unmutes.
            if direction == .output, volume > 0, hardware.isMuted(uid, direction) == true {
                hardware.setMuted(false, uid, direction)
            }
        }
        publish(volume: volume, direction)
        refreshControls(direction, isSameDevice: true)
    }

    private func setMuted(_ muted: Bool, _ direction: AudioDirection) {
        guard let uid = defaultUID(direction) else { return }
        if hardware.isMuted(uid, direction) != nil {
            hardware.setMuted(muted, uid, direction)
        } else if hardware.canSetVolume(of: uid, direction) {
            let saved = volumesBeforeMute[direction]?[uid]
            if muted, saved == nil {
                let volume = hardware.volume(of: uid, direction) ?? 1
                hardware.setVolume(0, of: uid, direction)
                volumesBeforeMute[direction, default: [:]][uid] = volume
            } else if !muted, let saved {
                volumesBeforeMute[direction]?[uid] = nil
                hardware.setVolume(saved, of: uid, direction)
            }
        }
        refreshControls(direction, isSameDevice: true)
    }

    private func refreshControls(_ direction: AudioDirection, isSameDevice: Bool) {
        let uid = defaultUID(direction)
        var volume = uid.flatMap { hardware.volume(of: $0, direction) }
        var isMuted = uid.flatMap { hardware.isMuted($0, direction) } ?? false
        if let uid, let saved = volumesBeforeMute[direction]?[uid] {
            if let current = volume, current > 0.001 {
                // Someone turned the volume up elsewhere, which ends the mute.
                volumesBeforeMute[direction]?[uid] = nil
            } else {
                (volume, isMuted) = (saved, true)
            }
        }
        let canSet = uid.map { hardware.canSetVolume(of: $0, direction) } ?? false
        // Devices round to their own steps; ignore that, so a dragged slider does not jitter.
        let shown = direction == .output ? outputVolume : inputGain
        if !isSameDevice || abs((volume ?? 1) - shown) >= 0.01 { publish(volume: volume ?? 1, direction) }
        if direction == .output {
            if isOutputMuted != isMuted { isOutputMuted = isMuted }
            if canSetOutputVolume != canSet { canSetOutputVolume = canSet }
        } else {
            if isInputMuted != isMuted { isInputMuted = isMuted }
            if canSetInputGain != canSet { canSetInputGain = canSet }
        }
    }

    private func publish(volume: Float, _ direction: AudioDirection) {
        if direction == .output { outputVolume = volume } else { inputGain = volume }
    }
}
