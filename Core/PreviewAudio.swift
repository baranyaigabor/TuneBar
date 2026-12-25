import Foundation
import Observation

// In-memory engine for SwiftUI previews and tests.

@MainActor @Observable
final class PreviewDeviceController: AudioDeviceControlling {
    var devices: [AudioDevice] = [
        AudioDevice(uid: "speakers", name: "MacBook Pro Speakers", transport: .builtIn, hasOutput: true, hasInput: false),
        AudioDevice(uid: "mic", name: "MacBook Pro Microphone", transport: .builtIn, hasOutput: false, hasInput: true),
        AudioDevice(uid: "airpods", name: "AirPods Pro", transport: .bluetooth, hasOutput: true, hasInput: true),
        AudioDevice(uid: "usb", name: "USB Audio Interface", transport: .usb, hasOutput: true, hasInput: true)
    ]
    var defaultOutputUID: String? = "speakers"
    var defaultInputUID: String? = "mic"
    var outputVolume: Float = 0.6
    var isOutputMuted = false
    var canSetOutputVolume = true
    var canMuteOutput = true
    var inputGain: Float = 0.7
    var isInputMuted = false
    var canSetInputGain = true
    var canMuteInput = true
    var priorities = DevicePriorities(outputs: ["airpods", "usb", "speakers"], inputs: ["usb", "mic"])
    var isAutoSwitchEnabled = true
    var micLock = MicLockConfiguration()

    func start() {}
    func stop() {}
    func selectOutput(uid: String) { defaultOutputUID = uid }
    func selectInput(uid: String) { defaultInputUID = uid }
    func setOutputVolume(_ volume: Float) { outputVolume = volume }
    func setOutputMuted(_ muted: Bool) { isOutputMuted = muted }
    func setInputGain(_ gain: Float) { inputGain = gain }
    func setInputMuted(_ muted: Bool) { isInputMuted = muted }
}

@MainActor @Observable
final class PreviewProcessController: ProcessAudioControlling {
    var apps: [AudioApp] = [
        AudioApp(bundleID: "com.apple.Music", name: "Music", isPlaying: true),
        AudioApp(bundleID: "com.apple.Safari", name: "Safari", isPlaying: true),
        AudioApp(bundleID: "com.apple.FaceTime", name: "FaceTime", isPlaying: false)
    ]
    var permission = CapturePermission.granted
    var failures: [String: String] = [:]
    private(set) var applied: [String: AppAudioSettings] = [:]

    func start() {}
    func stop() { applied = [:] }
    func apply(_ settings: AppAudioSettings, to bundleID: String) { applied[bundleID] = settings }
    func refreshPermission() {}
    func retry(_ bundleID: String) { failures[bundleID] = nil }
}

@MainActor @Observable
final class PreviewInputMeter: InputMetering {
    var level = InputLevel.silent
    var status = InputMeterStatus.measuring
    func start() { level = InputLevel(peak: 0.62, rms: 0.4) }
    func stop() { level = .silent }
}
