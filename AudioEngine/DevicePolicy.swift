import Foundation

/// The decisions behind Auto-Switch and Mic Lock, free of any hardware access.
enum DevicePolicy {
    /// The highest-priority connected device, or `nil` if none on the list is connected.
    static func preferred(_ priorities: [String], among connected: [AudioDevice], _ direction: AudioDirection) -> String? {
        let available = Set(connected.filter(direction.matches).map(\.uid))
        return priorities.first(where: available.contains)
    }

    /// The input Mic Lock holds. While the chosen one is disconnected the built-in microphone stands in,
    /// or on a Mac without one another wired input, so a Bluetooth headset cannot take over in the meantime.
    static func lockedInput(_ lock: MicLockConfiguration, among connected: [AudioDevice]) -> String? {
        guard lock.isEnabled else { return nil }
        let inputs = connected.filter(\.hasInput)
        if let wanted = lock.inputUID, inputs.contains(where: { $0.uid == wanted }) { return wanted }
        let standIn = inputs.first { $0.transport == .builtIn }
            ?? inputs.first { ![.bluetooth, .virtual, .aggregate].contains($0.transport) }
        return standIn?.uid
    }

    /// Volumes for each channel that set the loudest one to `volume` and keep the balance between them.
    static func channelVolumes(_ current: [Float], settingLoudestTo volume: Float) -> [Float] {
        let volume = min(max(volume, 0), 1)
        guard let loudest = current.max(), loudest > 0 else { return current.map { _ in volume } }
        return current.map { $0 / loudest * volume }
    }
}

enum AudioDirection: String, CaseIterable, Sendable {
    case output, input

    func matches(_ device: AudioDevice) -> Bool { self == .output ? device.hasOutput : device.hasInput }
}

/// Stops TuneBar from fighting another app that also insists on its own default device.
struct CorrectionLimiter {
    static let limit = 5
    static let window: Duration = .seconds(2)

    private var recent: [ContinuousClock.Instant] = []

    /// Records a correction and returns true, or returns false if there were too many just now.
    mutating func allow(at now: ContinuousClock.Instant = .now) -> Bool {
        recent.removeAll { $0.duration(to: now) >= Self.window }
        guard recent.count < Self.limit else { return false }
        recent.append(now)
        return true
    }
}
