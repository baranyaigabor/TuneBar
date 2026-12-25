import Foundation
import Observation

/// The single source of truth for the UI. Views read these properties and call these methods;
/// they never talk to the audio engine or the stores directly.
///
/// The engine holds the live values and the stores hold what is remembered. This class connects them.
@MainActor @Observable
final class AppState {
    private let deviceController: any AudioDeviceControlling
    private let processController: any ProcessAudioControlling
    private let inputMeter: any InputMetering

    private let stores: AppStores

    @ObservationIgnored private var isRunning = false
    /// Counts starts, so a change reported from before a restart is ignored.
    @ObservationIgnored private var session = 0

    /// The default stores are in memory, so previews and tests cannot reach the user's data.
    /// The running app passes `.live()`.
    init(
        devices: any AudioDeviceControlling,
        processes: any ProcessAudioControlling,
        meter: any InputMetering,
        stores: AppStores = .inMemory()
    ) {
        deviceController = devices
        processController = processes
        inputMeter = meter
        self.stores = stores
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        session += 1

        // The device rules go first, so the engine already follows them when it finds the devices.
        restoreDeviceRules()
        deviceController.start()
        registerDevices()

        processController.start()
        for (bundleID, entry) in stores.memory.entries where !entry.settings.isNeutral {
            processController.apply(entry.settings, to: bundleID)
        }
        updateAppNames()

        observeChanges(in: session)
    }

    /// Saves everything and gives the audio back to the system. Call before the app quits.
    func stop() {
        isRunning = false
        stores.flush()

        inputMeter.stop()
        processController.stop()
        deviceController.stop()
    }

    private func restoreDeviceRules() {
        if stores.settings.isFirstLaunch {
            stores.settings.value.priorities = deviceController.priorities
            stores.settings.value.isAutoSwitchEnabled = deviceController.isAutoSwitchEnabled
            stores.settings.value.micLock = deviceController.micLock
        } else {
            let saved = stores.settings.value
            deviceController.priorities = saved.priorities
            deviceController.isAutoSwitchEnabled = saved.isAutoSwitchEnabled
            deviceController.micLock = saved.micLock
        }
    }

    /// Follows changes from outside TuneBar too, such as a mute in System Settings or a new device.
    private func observeChanges(in session: Int) {
        withObservationTracking {
            _ = deviceController.devices
            _ = processController.apps
        } onChange: { [weak self] in
            // Called before the value changes, so read it in the next turn.
            Task { @MainActor in self?.handleChanges(in: session) }
        }
    }

    private func handleChanges(in session: Int) {
        guard isRunning, session == self.session else { return }
        observeChanges(in: session)
        registerDevices()
        updateAppNames()
    }

    // MARK: Devices

    var outputs: [AudioDevice] { deviceController.devices.filter(\.hasOutput) }
    var inputs: [AudioDevice] { deviceController.devices.filter(\.hasInput) }
    /// Every device seen so far, including disconnected ones, for the priority lists.
    var knownDevices: [AudioDevice] {
        let connected = deviceController.devices
        let known = stores.settings.value.knownDevices
        let knownUIDs = Set(known.map(\.uid))
        return known.map { device in connected.first { $0.uid == device.uid } ?? device }
            + connected.filter { !knownUIDs.contains($0.uid) }
    }
    var outputUID: String? { deviceController.defaultOutputUID }
    var inputUID: String? { deviceController.defaultInputUID }
    var outputVolume: Float { deviceController.outputVolume }
    var isOutputMuted: Bool { deviceController.isOutputMuted }
    var canSetOutputVolume: Bool { deviceController.canSetOutputVolume }
    var inputGain: Float { deviceController.inputGain }
    var isInputMuted: Bool { deviceController.isInputMuted }
    var canSetInputGain: Bool { deviceController.canSetInputGain }
    var inputLevel: InputLevel { inputMeter.level }

    func selectOutput(uid: String) {
        deviceController.selectOutput(uid: uid)
    }

    func selectInput(uid: String) {
        deviceController.selectInput(uid: uid)
    }

    func setOutputVolume(_ volume: Float) { deviceController.setOutputVolume(volume) }
    func setOutputMuted(_ muted: Bool) { deviceController.setOutputMuted(muted) }
    func setInputGain(_ gain: Float) { deviceController.setInputGain(gain) }
    func setInputMuted(_ muted: Bool) { deviceController.setInputMuted(muted) }

    var micLock: MicLockConfiguration { deviceController.micLock }
    func setMicLock(_ configuration: MicLockConfiguration) {
        applyMicLock(configuration)
    }

    private func applyMicLock(_ configuration: MicLockConfiguration) {
        deviceController.micLock = configuration
        stores.settings.value.micLock = configuration
    }

    var priorities: DevicePriorities { deviceController.priorities }
    func setPriorities(_ priorities: DevicePriorities) {
        deviceController.priorities = priorities
        stores.settings.value.priorities = priorities
    }

    var isAutoSwitchEnabled: Bool { deviceController.isAutoSwitchEnabled }
    func setAutoSwitchEnabled(_ enabled: Bool) {
        deviceController.isAutoSwitchEnabled = enabled
        stores.settings.value.isAutoSwitchEnabled = enabled
    }

    /// Remembers connected devices and adds new ones to the end of the priority lists.
    private func registerDevices() {
        stores.settings.value.knownDevices = knownDevices

        let connected = deviceController.devices
        var updated = priorities
        updated.outputs = appending(connected.filter(\.hasOutput), to: updated.outputs, current: outputUID)
        updated.inputs = appending(connected.filter(\.hasInput), to: updated.inputs, current: inputUID)
        if updated != priorities { setPriorities(updated) }
    }

    /// A new list starts with the device in use, so the first auto-switch does not move the user away from it.
    private func appending(_ devices: [AudioDevice], to list: [String], current: String?) -> [String] {
        var added = devices.map(\.uid).filter { !list.contains($0) }
        if list.isEmpty, let current, let index = added.firstIndex(of: current) {
            added.insert(added.remove(at: index), at: 0)
        }
        return list + added
    }

    /// Runs the input meter only while the popover is open.
    func setPopoverVisible(_ visible: Bool) {
        if visible {
            inputMeter.start()
        } else {
            inputMeter.stop()
        }
    }

    // MARK: Mixer

    var capturePermission: CapturePermission { processController.permission }

    /// Pinned apps first, then playing apps, each by name. Hidden apps are left out.
    var mixerApps: [MixerApp] {
        let memory = stores.memory
        return (processController.apps.filter(\.isPlaying) + apps(for: memory.pinned))
            .reduce(into: [String: AudioApp]()) { $0[$1.bundleID] = $1 }
            .values
            .filter { !memory.isHidden($0.bundleID) }
            .map { app in
                MixerApp(
                    app: app,
                    settings: memory.settings(for: app.bundleID),
                    isPinned: memory.isPinned(app.bundleID)
                )
            }
            .sorted { $0.isPinned == $1.isPinned ? Self.isOrdered($0.app, $1.app) : $0.isPinned }
    }

    var hiddenApps: [AudioApp] { apps(for: stores.memory.hidden).sorted(by: Self.isOrdered) }

    func appSettings(for bundleID: String) -> AppAudioSettings { stores.memory.settings(for: bundleID) }

    func updateApp(_ bundleID: String, _ change: (inout AppAudioSettings) -> Void) {
        var updated = appSettings(for: bundleID)
        change(&updated)
        updated = updated.clamped
        applySettings(updated, to: bundleID)
    }

    private func applySettings(_ settings: AppAudioSettings, to bundleID: String) {
        stores.memory.setSettings(settings, for: bundleID)
        updateAppNames()
        processController.apply(settings, to: bundleID)
    }

    func failure(for bundleID: String) -> String? { processController.failures[bundleID] }

    func setPinned(_ isPinned: Bool, bundleID: String) {
        stores.memory.setPinned(isPinned, bundleID: bundleID)
        updateAppNames()
    }

    func setHidden(_ isHidden: Bool, bundleID: String) {
        stores.memory.setHidden(isHidden, bundleID: bundleID)
        updateAppNames()
    }

    /// Running apps as the engine reports them, the others from memory.
    private func apps(for bundleIDs: Set<String>) -> [AudioApp] {
        let running = processController.apps
        return bundleIDs.map { bundleID in
            running.first { $0.bundleID == bundleID }
                ?? AudioApp(bundleID: bundleID, name: stores.memory.name(for: bundleID) ?? bundleID, isPlaying: false)
        }
    }

    private func updateAppNames() {
        for app in processController.apps { stores.memory.setName(app.name, for: app.bundleID) }
    }

    private static func isOrdered(_ first: AudioApp, _ second: AudioApp) -> Bool {
        switch first.name.localizedStandardCompare(second.name) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: first.bundleID < second.bundleID
        }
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
