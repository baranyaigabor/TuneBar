import Foundation
import Observation
import os

/// Where the popover can be open.
enum PopoverPlace {
    case menuBar
    /// The window that the Control Center button opens.
    case controlCenter
}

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
    @ObservationIgnored private var commandObserver: SharedSignalObserver?
    @ObservationIgnored private var publishedSnapshot: SharedSnapshot?
    @ObservationIgnored private var handledCommands: [UUID] = []
    /// Apps that play now or did a moment ago, so a row does not vanish under the pointer between two songs.
    private var recentlyPlaying: Set<String> = []
    @ObservationIgnored private var departures: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let lingerTime: Duration
    /// The windows that show the popover right now. Moving from one to the other can overlap.
    private var visiblePopovers: Set<PopoverPlace> = []
    var isPopoverVisible: Bool { !visiblePopovers.isEmpty }
    /// Opens the popover without the menu bar icon. Set by the app before `start()`.
    @ObservationIgnored var showMenu: @MainActor () -> Void = {}
    private let logger = Logger(subsystem: "com.baranyaigabor.tunebar", category: "state")

    /// The default stores are in memory, so previews and tests cannot reach the user's data.
    /// The running app passes `.live()`.
    init(
        devices: any AudioDeviceControlling,
        processes: any ProcessAudioControlling,
        meter: any InputMetering,
        stores: AppStores = .inMemory(),
        lingerTime: Duration = .seconds(5)
    ) {
        deviceController = devices
        processController = processes
        inputMeter = meter
        self.stores = stores
        self.lingerTime = lingerTime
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
        updateRecentlyPlaying()
        refreshLaunchesAtLogin()

        // Listen before reading, so a command sent in between is not missed.
        if stores.shared != nil {
            commandObserver = SharedSignalObserver(.commandPosted) { [weak self] in
                Task { @MainActor in self?.runWaitingCommands() }
            }
        }
        runWaitingCommands()
        publishSnapshot()
        observeChanges(in: session)
    }

    /// Saves everything and gives the audio back to the system. Call before the app quits.
    func stop() {
        if isRunning {
            isRunning = false
            // Tells Control Center that nothing holds these settings any more.
            publishSnapshot()
        }
        commandObserver?.cancel()
        commandObserver = nil
        stores.flush()
        departures.values.forEach { $0.cancel() }
        departures = [:]
        recentlyPlaying = []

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
            _ = currentSnapshot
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
        updateRecentlyPlaying()
        publishSnapshot()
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
    /// False for a device with neither a mute nor a volume control.
    var canMuteOutput: Bool { deviceController.canMuteOutput }
    var canMuteInput: Bool { deviceController.canMuteInput }
    var inputLevel: InputLevel { inputMeter.level }
    var inputMeterStatus: InputMeterStatus { inputMeter.status }

    func selectOutput(uid: String) {
        deviceController.selectOutput(uid: uid)
        clearActiveProfile { $0.outputUID != nil && $0.outputUID != uid }
    }

    /// While Mic Lock is on, the lock moves to the chosen microphone; otherwise the engine would undo the choice.
    /// Choosing a Bluetooth one turns the lock off, because holding that is what the lock should prevent.
    func selectInput(uid: String) {
        if micLock.isEnabled, micLock.inputUID != uid {
            let isBluetooth = inputs.first { $0.uid == uid }?.transport == .bluetooth
            setMicLock(isBluetooth
                ? MicLockConfiguration(isEnabled: false, inputUID: micLock.inputUID)
                : MicLockConfiguration(isEnabled: true, inputUID: uid))
        }
        deviceController.selectInput(uid: uid)
        clearActiveProfile { $0.inputUID != nil && $0.inputUID != uid }
    }

    func setOutputVolume(_ volume: Float) { deviceController.setOutputVolume(volume) }
    func setOutputMuted(_ muted: Bool) { deviceController.setOutputMuted(muted) }
    func setInputGain(_ gain: Float) { deviceController.setInputGain(gain) }
    func setInputMuted(_ muted: Bool) { deviceController.setInputMuted(muted) }

    var micLock: MicLockConfiguration { deviceController.micLock }
    /// Without a chosen microphone the lock holds the one in use, unless that is the Bluetooth one it guards against.
    func setMicLock(_ requested: MicLockConfiguration) {
        var configuration = requested
        if configuration.isEnabled, configuration.inputUID == nil,
           let current = inputs.first(where: { $0.uid == inputUID }), current.transport != .bluetooth {
            configuration.inputUID = current.uid
        }
        applyMicLock(configuration)
        clearActiveProfile { $0.micLock != nil && $0.micLock != configuration }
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

    /// Removes a disconnected device from the priority lists. It is new again if it ever comes back.
    func forgetDevice(uid: String) {
        guard !deviceController.devices.contains(where: { $0.uid == uid }) else { return }
        stores.settings.value.knownDevices.removeAll { $0.uid == uid }
        var updated = priorities
        updated.outputs.removeAll { $0 == uid }
        updated.inputs.removeAll { $0 == uid }
        setPriorities(updated)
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

    /// Runs the input meter only while the popover is open somewhere.
    func setPopoverVisible(_ visible: Bool, in place: PopoverPlace = .menuBar) {
        if visible {
            visiblePopovers.insert(place)
        } else {
            visiblePopovers.remove(place)
        }
        if isPopoverVisible {
            inputMeter.start()
            processController.refreshPermission()
            refreshLaunchesAtLogin()
        } else {
            inputMeter.stop()
        }
    }

    // MARK: Mixer

    var capturePermission: CapturePermission { processController.permission }

    private func updateRecentlyPlaying() {
        let playing = Set(processController.apps.filter(\.isPlaying).map(\.bundleID))
        if !playing.isSubset(of: recentlyPlaying) { recentlyPlaying.formUnion(playing) }
        for bundleID in playing { departures.removeValue(forKey: bundleID)?.cancel() }
        for bundleID in recentlyPlaying.subtracting(playing) where departures[bundleID] == nil {
            departures[bundleID] = Task { [weak self, lingerTime] in
                try? await Task.sleep(for: lingerTime)
                guard !Task.isCancelled, let self else { return }
                departures[bundleID] = nil
                recentlyPlaying.remove(bundleID)
            }
        }
    }

    /// Pinned apps first, then playing apps, each by name. Hidden apps are left out.
    var mixerApps: [MixerApp] {
        let memory = stores.memory
        let playing = processController.apps.filter { $0.isPlaying || recentlyPlaying.contains($0.bundleID) }
        return (playing + apps(for: memory.pinned))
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
        clearActiveProfile { profile in profile.apps[bundleID].map { $0 != updated } ?? false }
    }

    private func applySettings(_ settings: AppAudioSettings, to bundleID: String) {
        stores.memory.setSettings(settings, for: bundleID)
        updateAppNames()
        processController.apply(settings, to: bundleID)
    }

    func failure(for bundleID: String) -> String? { processController.failures[bundleID] }
    func retryApp(_ bundleID: String) { processController.retry(bundleID) }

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

    var profiles: [AudioProfile] { stores.profiles.profiles }
    /// Cleared when the user changes something the active profile stores.
    /// Auto-switch and changes made outside TuneBar do not clear it.
    var activeProfileID: UUID? { stores.profiles.activeProfileID }

    /// Applies what the profile stores and leaves everything else alone: apps it does not mention keep
    /// their settings, and a disconnected device is skipped. A profile nothing was saved in yet, such as the
    /// default ones, saves the current setup instead, so there is something to come back to.
    func activateProfile(id: UUID) {
        guard let profile = stores.profiles.profile(id: id) else { return }
        guard !profile.isEmpty else {
            captureProfile(id: id)
            return
        }
        // First, so the engine does not hold the old microphone against the profile's input.
        if let micLock = profile.micLock { applyMicLock(micLock) }
        if let uid = profile.outputUID, outputs.contains(where: { $0.uid == uid }) {
            deviceController.selectOutput(uid: uid)
        }
        if let uid = profile.inputUID, inputs.contains(where: { $0.uid == uid }) {
            deviceController.selectInput(uid: uid)
        }
        for (bundleID, settings) in profile.apps { applySettings(settings.clamped, to: bundleID) }
        stores.profiles.activeProfileID = id
    }

    /// Saves the current setup as a new profile, which becomes the active one.
    func createProfile(name: String, symbolName: String) {
        let profile = capturingSetup(in: AudioProfile(name: name, symbolName: symbolName))
        stores.profiles.add(profile)
        stores.profiles.activeProfileID = profile.id
    }

    /// Overwrites a profile with the current setup and makes it the active one.
    func captureProfile(id: UUID) {
        guard let profile = stores.profiles.profile(id: id) else { return }
        stores.profiles.replace(capturingSetup(in: profile))
        stores.profiles.activeProfileID = id
    }

    func renameProfile(id: UUID, name: String, symbolName: String) {
        guard var profile = stores.profiles.profile(id: id) else { return }
        profile.name = name
        profile.symbolName = symbolName
        stores.profiles.replace(profile)
    }

    func deleteProfile(id: UUID) { stores.profiles.delete(id: id) }

    /// Stores the apps the user can see or has adjusted: playing, pinned, or with settings of their own.
    /// Neutral ones count too, so the profile can bring them back to neutral.
    private func capturingSetup(in profile: AudioProfile) -> AudioProfile {
        let adjusted = stores.memory.entries.filter { $0.value.isPinned || !$0.value.settings.isNeutral }.keys
        let playing = processController.apps.filter(\.isPlaying).map(\.bundleID)
        var profile = profile
        profile.outputUID = outputUID
        profile.inputUID = inputUID
        profile.micLock = micLock
        profile.apps = Set(playing).union(adjusted).reduce(into: [:]) { $0[$1] = appSettings(for: $1) }
        return profile
    }

    private func clearActiveProfile(if differs: (AudioProfile) -> Bool) {
        guard let profile = stores.profiles.activeProfile, differs(profile) else { return }
        stores.profiles.activeProfileID = nil
    }

    // MARK: Control Center

    private var currentSnapshot: SharedSnapshot {
        SharedSnapshot(
            isRunning: isRunning,
            isMicMuted: isInputMuted,
            canMuteMic: canMuteInput,
            isMicLockEnabled: micLock.isEnabled,
            profiles: profiles.map { SharedProfile(id: $0.id, name: $0.name, symbolName: $0.symbolName) },
            activeProfileID: activeProfileID,
            handledCommands: handledCommands
        )
    }

    private func publishSnapshot(always: Bool = false) {
        guard let shared = stores.shared else { return }
        let snapshot = currentSnapshot
        guard always || snapshot != publishedSnapshot else { return }
        do {
            try shared.saveSnapshot(snapshot)
            publishedSnapshot = snapshot
            stores.reloadControls()
        } catch {
            logger.error("Cannot publish the Control Center snapshot: \(error)")
        }
    }

    private func runWaitingCommands() {
        guard isRunning, let commands = stores.shared?.drainCommands(), !commands.isEmpty else { return }
        for received in commands {
            switch received.command {
            case .setMicMuted(let isMuted):
                setInputMuted(isMuted)
            case .setMicLock(let isEnabled):
                var configuration = micLock
                configuration.isEnabled = isEnabled
                setMicLock(configuration)
            case .switchProfile(let id):
                activateProfile(id: id)
            case .showMenu:
                showMenu()
            }
        }
        handledCommands = (handledCommands + commands.map(\.id)).suffix(20)
        // A control shows the requested state at once. If nothing changed, it must go back to the real one.
        publishSnapshot(always: true)
    }

    // MARK: General

    /// Without the icon the menu still opens from Control Center, and when TuneBar is opened again.
    var showsMenuBarIcon: Bool { stores.settings.value.showsMenuBarIcon }
    func setShowsMenuBarIcon(_ shows: Bool) {
        // SwiftUI writes the value back on every update, and storing it again would cause the next one.
        guard shows != showsMenuBarIcon else { return }
        stores.settings.value.showsMenuBarIcon = shows
    }

    /// Experimental: the Sound module in Control Center opens the menu instead of its own panel.
    var opensFromSoundModule: Bool { stores.settings.value.opensFromSoundModule }
    func setOpensFromSoundModule(_ opens: Bool) { stores.settings.value.opensFromSoundModule = opens }
    /// True while the option waits for the Accessibility permission. Set by `SoundModuleInput`.
    var soundModuleNeedsPermission = false

    /// The real status, which the user can also change in System Settings.
    private(set) var launchesAtLogin = false
    /// Why the last change failed, or `nil`.
    private(set) var launchAtLoginError: String?

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            try stores.loginItem.setEnabled(enabled)
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
            logger.error("Cannot change launch at login: \(error)")
        }
        refreshLaunchesAtLogin()
    }

    /// Reads the status again. Call when a view that shows it appears.
    func refreshLaunchesAtLogin() { launchesAtLogin = stores.loginItem.isEnabled }
}
