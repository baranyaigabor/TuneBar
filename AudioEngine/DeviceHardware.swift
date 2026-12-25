import AudioToolbox
import CoreAudio

enum DeviceHardwareEvent: Equatable {
    case devicesChanged
    case defaultChanged(AudioDirection)
    /// Volume or mute of the watched device.
    case controlsChanged(AudioDirection)
    /// The audio server restarted; listeners on devices are gone.
    case restarted
}

/// Reads and writes the audio devices of the Mac. `AudioDeviceManager` holds the rules.
@MainActor
protocol DeviceHardware: AnyObject {
    /// Connected devices the user can choose, without TuneBar's own.
    func devices() -> [AudioDevice]
    func defaultUID(_ direction: AudioDirection) -> String?
    func setDefault(_ uid: String, _ direction: AudioDirection)

    /// `nil` when the device has no volume control.
    func volume(of uid: String, _ direction: AudioDirection) -> Float?
    func canSetVolume(of uid: String, _ direction: AudioDirection) -> Bool
    func setVolume(_ volume: Float, of uid: String, _ direction: AudioDirection)
    /// `nil` when the device has no mute control that can be changed.
    func isMuted(_ uid: String, _ direction: AudioDirection) -> Bool?
    func setMuted(_ muted: Bool, _ uid: String, _ direction: AudioDirection)

    func startObserving(_ handler: @escaping (DeviceHardwareEvent) -> Void)
    /// Sends `controlsChanged` for this device only.
    func watchControls(of uid: String?, _ direction: AudioDirection)
    func stopObserving()
}

@MainActor
final class CoreAudioDeviceHardware: DeviceHardware {
    private var handler: ((DeviceHardwareEvent) -> Void)?
    private var systemListeners: [PropertyListener] = []
    private var controlListeners: [AudioDirection: [PropertyListener]] = [:]

    // MARK: Devices

    func devices() -> [AudioDevice] {
        AudioObjectID.system.readArray(AudioProperty(kAudioHardwarePropertyDevices), of: AudioObjectID(0)).compactMap { device in
            guard let uid = device.readString(AudioProperty(kAudioDevicePropertyDeviceUID)), !OwnedAggregate.owns(uid: uid),
                  device.readFlag(AudioProperty(kAudioDevicePropertyIsHidden)) != true else { return nil }
            let hasOutput = device.isSelectable(.output)
            let hasInput = device.isSelectable(.input)
            guard hasOutput || hasInput else { return nil }
            return AudioDevice(
                uid: uid, name: device.readString(AudioProperty(kAudioObjectPropertyName)) ?? uid,
                transport: device.transport, hasOutput: hasOutput, hasInput: hasInput
            )
        }
    }

    func defaultUID(_ direction: AudioDirection) -> String? {
        AudioObjectID.system.read(direction.defaultDevice, initial: AudioObjectID(0))?
            .readString(AudioProperty(kAudioDevicePropertyDeviceUID))
    }

    func setDefault(_ uid: String, _ direction: AudioDirection) {
        guard let device = AudioObjectID.device(uid: uid) else { return }
        // A failure leaves the default as it was, which the UI keeps showing.
        try? AudioObjectID.system.write(direction.defaultDevice, device)
    }

    // MARK: Controls

    func volume(of uid: String, _ direction: AudioDirection) -> Float? {
        guard let device = AudioObjectID.device(uid: uid) else { return nil }
        return device.volumeControls(direction).compactMap { device.read($0, initial: Float(0)) }.max()
    }

    func canSetVolume(of uid: String, _ direction: AudioDirection) -> Bool {
        guard let device = AudioObjectID.device(uid: uid) else { return false }
        return device.volumeControls(direction).contains(where: device.isSettable)
    }

    func setVolume(_ volume: Float, of uid: String, _ direction: AudioDirection) {
        guard let device = AudioObjectID.device(uid: uid) else { return }
        let controls = device.volumeControls(direction)
        let current = controls.map { device.read($0, initial: Float(0)) ?? 0 }
        for (control, value) in zip(controls, DevicePolicy.channelVolumes(current, settingLoudestTo: volume)) {
            try? device.write(control, value)
        }
    }

    func isMuted(_ uid: String, _ direction: AudioDirection) -> Bool? {
        guard let device = AudioObjectID.device(uid: uid) else { return nil }
        let controls = device.muteControls(direction)
        return controls.isEmpty ? nil : controls.allSatisfy { device.readFlag($0) ?? false }
    }

    func setMuted(_ muted: Bool, _ uid: String, _ direction: AudioDirection) {
        guard let device = AudioObjectID.device(uid: uid) else { return }
        for control in device.muteControls(direction) { try? device.write(control, UInt32(muted ? 1 : 0)) }
    }

    // MARK: Observing

    func startObserving(_ handler: @escaping (DeviceHardwareEvent) -> Void) {
        stopObserving()
        self.handler = handler
        systemListeners = [
            PropertyListener(.system, AudioProperty(kAudioHardwarePropertyDevices)) { handler(.devicesChanged) },
            PropertyListener(.system, AudioDirection.output.defaultDevice) { handler(.defaultChanged(.output)) },
            PropertyListener(.system, AudioDirection.input.defaultDevice) { handler(.defaultChanged(.input)) },
            PropertyListener(.system, AudioProperty(kAudioHardwarePropertyServiceRestarted)) { [weak self] in
                // The new server does not know our listeners.
                self?.startObserving(handler)
                handler(.restarted)
            }
        ]
    }

    func watchControls(of uid: String?, _ direction: AudioDirection) {
        controlListeners[direction]?.forEach { $0.cancel() }
        controlListeners[direction] = nil
        guard let handler, let uid, let device = AudioObjectID.device(uid: uid) else { return }
        controlListeners[direction] = (device.volumeControls(direction) + device.muteControls(direction)).map {
            PropertyListener(device, $0) { handler(.controlsChanged(direction)) }
        }
    }

    func stopObserving() {
        handler = nil
        systemListeners.forEach { $0.cancel() }
        systemListeners = []
        for direction in AudioDirection.allCases { watchControls(of: nil, direction) }
    }
}

private extension AudioDirection {
    var scope: AudioObjectPropertyScope {
        self == .output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
    }

    var defaultDevice: AudioProperty {
        AudioProperty(self == .output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice)
    }
}

private extension AudioObjectID {
    private static let highestChannel: AudioObjectPropertyElement = 32

    func isSelectable(_ direction: AudioDirection) -> Bool {
        streamCount(direction.scope) > 0
            && readFlag(AudioProperty(kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: direction.scope)) != false
    }

    /// The system's combined volume if there is one, else the main volume, else one per channel.
    func volumeControls(_ direction: AudioDirection) -> [AudioProperty] {
        let virtual = AudioProperty(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: direction.scope)
        return has(virtual) ? [virtual] : controls(kAudioDevicePropertyVolumeScalar, direction)
    }

    /// Empty unless the mute can be changed.
    func muteControls(_ direction: AudioDirection) -> [AudioProperty] {
        controls(kAudioDevicePropertyMute, direction).filter(isSettable)
    }

    private func controls(_ selector: AudioObjectPropertySelector, _ direction: AudioDirection) -> [AudioProperty] {
        let main = AudioProperty(selector, scope: direction.scope)
        if has(main) { return [main] }
        return (1...Self.highestChannel).map { AudioProperty(selector, scope: direction.scope, element: $0) }.filter(has)
    }
}
