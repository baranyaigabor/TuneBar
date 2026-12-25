import Foundation
import Observation

/// The single source of truth for the UI. Views read these properties and call these methods;
/// they never talk to the audio engine or the stores directly.
///
/// Skeleton: signatures are the contract, persistence and rules belong to the state module.
@MainActor @Observable
final class AppState {
    private let deviceController: any AudioDeviceControlling
    private let processController: any ProcessAudioControlling
    private let inputMeter: any InputMetering

    private var settings: [String: AppAudioSettings] = [:]
    private var pinned: Set<String> = []
    private var hidden: Set<String> = []

    init(
        devices: any AudioDeviceControlling,
        processes: any ProcessAudioControlling,
        meter: any InputMetering
    ) {
        deviceController = devices
        processController = processes
        inputMeter = meter
    }

    func start() {
        deviceController.start()
        processController.start()
    }

    func stop() {
        inputMeter.stop()
        processController.stop()
        deviceController.stop()
    }

    // MARK: Devices

    var outputs: [AudioDevice] { deviceController.devices.filter(\.hasOutput) }
    var inputs: [AudioDevice] { deviceController.devices.filter(\.hasInput) }
    /// Every device seen so far, including disconnected ones, for the priority lists.
    var knownDevices: [AudioDevice] { deviceController.devices }
    var outputUID: String? { deviceController.defaultOutputUID }
    var inputUID: String? { deviceController.defaultInputUID }
    var outputVolume: Float { deviceController.outputVolume }
    var isOutputMuted: Bool { deviceController.isOutputMuted }
    var canSetOutputVolume: Bool { deviceController.canSetOutputVolume }
    var inputGain: Float { deviceController.inputGain }
    var isInputMuted: Bool { deviceController.isInputMuted }
    var canSetInputGain: Bool { deviceController.canSetInputGain }
    var inputLevel: InputLevel { inputMeter.level }

    func selectOutput(uid: String) { deviceController.selectOutput(uid: uid) }
    func selectInput(uid: String) { deviceController.selectInput(uid: uid) }
    func setOutputVolume(_ volume: Float) { deviceController.setOutputVolume(volume) }
    func setOutputMuted(_ muted: Bool) { deviceController.setOutputMuted(muted) }
    func setInputGain(_ gain: Float) { deviceController.setInputGain(gain) }
    func setInputMuted(_ muted: Bool) { deviceController.setInputMuted(muted) }

    var micLock: MicLockConfiguration { deviceController.micLock }
    func setMicLock(_ configuration: MicLockConfiguration) { deviceController.micLock = configuration }

    var priorities: DevicePriorities { deviceController.priorities }
    func setPriorities(_ priorities: DevicePriorities) { deviceController.priorities = priorities }
    var isAutoSwitchEnabled: Bool { deviceController.isAutoSwitchEnabled }
    func setAutoSwitchEnabled(_ enabled: Bool) { deviceController.isAutoSwitchEnabled = enabled }

    /// Runs the input meter only while the popover is open.
    func setPopoverVisible(_ visible: Bool) {
        if visible { inputMeter.start() } else { inputMeter.stop() }
    }

    // MARK: Mixer

    var capturePermission: CapturePermission { processController.permission }

    /// Pinned apps first, then playing apps by name. Hidden apps are left out.
    var mixerApps: [MixerApp] {
        processController.apps
            .filter { !hidden.contains($0.bundleID) && ($0.isPlaying || pinned.contains($0.bundleID)) }
            .map { MixerApp(app: $0, settings: appSettings(for: $0.bundleID), isPinned: pinned.contains($0.bundleID)) }
    }

    var hiddenApps: [AudioApp] { processController.apps.filter { hidden.contains($0.bundleID) } }

    func appSettings(for bundleID: String) -> AppAudioSettings { settings[bundleID] ?? .neutral }

    func updateApp(_ bundleID: String, _ change: (inout AppAudioSettings) -> Void) {
        var updated = appSettings(for: bundleID)
        change(&updated)
        updated = updated.clamped
        settings[bundleID] = updated
        processController.apply(updated, to: bundleID)
    }

    func failure(for bundleID: String) -> String? { processController.failures[bundleID] }

    func setPinned(_ isPinned: Bool, bundleID: String) {
        if isPinned { pinned.insert(bundleID) } else { pinned.remove(bundleID) }
    }

    func setHidden(_ isHidden: Bool, bundleID: String) {
        if isHidden { hidden.insert(bundleID) } else { hidden.remove(bundleID) }
    }

    // MARK: Profiles

    private(set) var profiles: [AudioProfile] = []
    /// Cleared when the user changes something the active profile stores.
    private(set) var activeProfileID: UUID?

    func activateProfile(id: UUID) { activeProfileID = id }
    /// Saves the current setup as a new profile.
    func createProfile(name: String, symbolName: String) {
        profiles.append(AudioProfile(name: name, symbolName: symbolName))
    }
    /// Overwrites a profile with the current setup.
    func captureProfile(id: UUID) {}
    func renameProfile(id: UUID, name: String, symbolName: String) {}
    func deleteProfile(id: UUID) { profiles.removeAll { $0.id == id } }

    // MARK: General

    private(set) var launchesAtLogin = false
    func setLaunchesAtLogin(_ enabled: Bool) { launchesAtLogin = enabled }
}
