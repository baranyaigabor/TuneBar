import Foundation
import Testing

@MainActor @Suite struct AppStateProfileTests {
    private let directory: TemporaryDirectory
    init() throws { directory = try TemporaryDirectory() }

    @Test func activationAppliesDevicesLockAndApps() {
        let launch = Launch(directory)
        let state = launch.state
        state.selectOutput(uid: "usb")
        state.selectInput(uid: "usb")
        state.setMicLock(MicLockConfiguration(isEnabled: true, inputUID: "usb"))
        state.updateApp(music) { $0.volume = 0.2 }
        state.createProfile(name: "Night", symbolName: "moon.fill")
        let id = state.profiles.last!.id
        #expect(state.activeProfileID == id)

        state.selectOutput(uid: "speakers")
        state.selectInput(uid: "mic")
        state.setMicLock(MicLockConfiguration())
        state.updateApp(music) { $0.volume = 1 }
        #expect(state.activeProfileID == nil)

        state.activateProfile(id: id)
        #expect(state.activeProfileID == id)
        #expect(state.outputUID == "usb")
        #expect(state.inputUID == "usb")
        #expect(state.micLock == MicLockConfiguration(isEnabled: true, inputUID: "usb"))
        #expect(launch.processes.applied[music]?.volume == 0.2)
        #expect(state.appSettings(for: music).volume == 0.2)
    }

    /// The preview engine does not enforce Mic Lock, so this uses the real rules.
    @Test func activationMovesALockedMicrophone() {
        let hardware = FakeDeviceHardware()
        hardware.list.append(FakeDeviceHardware.usbMic)
        let state = AppState(
            devices: AudioDeviceManager(hardware: hardware), processes: PreviewProcessController(), meter: PreviewInputMeter()
        )
        state.start()
        state.selectInput(uid: "usb")
        state.setMicLock(MicLockConfiguration(isEnabled: true, inputUID: "usb"))
        state.createProfile(name: "Desk", symbolName: "desktopcomputer")
        let desk = state.profiles.last!.id
        state.setMicLock(MicLockConfiguration(isEnabled: true, inputUID: "mic"))
        #expect(state.inputUID == "mic")
        state.setInputMuted(true)
        state.activateProfile(id: desk)
        #expect(state.inputUID == "usb" && state.activeProfileID == desk)
        #expect(state.isInputMuted)
    }

    @Test func activationLeavesUnmentionedAppsAlone() {
        let launch = Launch(directory)
        launch.state.captureProfile(id: launch.state.profiles[0].id)
        launch.state.updateApp(faceTime) { $0.volume = 0.4 }
        launch.state.activateProfile(id: launch.state.profiles[0].id)
        #expect(launch.state.appSettings(for: faceTime).volume == 0.4)
        launch.state.updateApp(faceTime) { $0.volume = 0.5 }
        #expect(launch.state.activeProfileID != nil)
    }

    @Test func activationSkipsADisconnectedDevice() {
        let launch = Launch(directory)
        launch.state.selectOutput(uid: "airpods")
        launch.state.createProfile(name: "Pods", symbolName: "airpods")
        let id = launch.state.profiles.last!.id
        launch.devices.devices.removeAll { $0.uid == "airpods" }
        launch.devices.defaultOutputUID = "speakers"
        launch.state.activateProfile(id: id)
        #expect(launch.state.outputUID == "speakers")
        #expect(launch.state.activeProfileID == id)
        #expect(launch.state.profiles.last?.outputUID == "airpods")
    }

    @Test func aDefaultProfileSavesTheSetupTheFirstTime() {
        let state = Launch(directory).state
        let (work, gaming) = (state.profiles[0].id, state.profiles[1].id)
        let lock = MicLockConfiguration(isEnabled: true, inputUID: "usb")
        state.setMicLock(lock)
        state.updateApp(music) { $0.volume = 0.2 }
        state.activateProfile(id: work)
        #expect(state.micLock == lock && state.activeProfileID == work)
        #expect(!state.profiles[0].isEmpty && state.profiles[1].isEmpty)

        state.updateApp(music) { $0.volume = 1.2 }
        state.setMicLock(MicLockConfiguration())
        state.activateProfile(id: gaming)
        state.activateProfile(id: work)
        #expect(state.appSettings(for: music).volume == 0.2 && state.micLock == lock)
        state.activateProfile(id: gaming)
        #expect(state.appSettings(for: music).volume == 1.2 && !state.micLock.isEnabled)
    }

    @Test func unknownProfileIsIgnored() {
        let launch = Launch(directory)
        launch.state.activateProfile(id: UUID())
        #expect(launch.state.activeProfileID == nil)
    }

    enum Change: CaseIterable {
        case output, input, lock, app
    }

    @Test(arguments: Change.allCases)
    func changingAStoredValueClearsTheActiveProfile(change: Change) {
        let state = Launch(directory).state
        state.createProfile(name: "Now", symbolName: "star")
        #expect(state.activeProfileID != nil)
        switch change {
        case .output: state.selectOutput(uid: "usb")
        case .input: state.selectInput(uid: "usb")
        case .lock: state.setMicLock(MicLockConfiguration(isEnabled: true))
        case .app: state.updateApp(music) { $0.isMuted = true }
        }
        #expect(state.activeProfileID == nil)
    }

    @Test func changesTheProfileDoesNotStoreKeepItActive() async throws {
        let launch = Launch(directory)
        let state = launch.state
        state.createProfile(name: "Now", symbolName: "star")
        state.setOutputVolume(0.1)
        state.setInputGain(0.1)
        state.setInputMuted(true)
        state.setPinned(true, bundleID: music)
        state.selectOutput(uid: "speakers")
        state.updateApp(music) { $0.volume = 1 }
        // Auto-switch changes the device inside the engine.
        launch.devices.devices.removeAll { $0.uid == "speakers" }
        launch.devices.selectOutput(uid: "airpods")
        try await Task.sleep(for: .milliseconds(30))
        #expect(state.activeProfileID != nil)
    }

    @Test func activeProfileSurvivesARelaunch() {
        let first = Launch(directory)
        first.state.activateProfile(id: first.state.profiles[1].id)
        first.state.stop()
        #expect(Launch(directory).state.activeProfileID == first.state.profiles[1].id)
    }

    @Test func captureStoresPlayingPinnedAndAdjustedApps() {
        let launch = Launch(directory)
        let state = launch.state
        launch.processes.apps.append(AudioApp(bundleID: "idle", name: "Idle", isPlaying: false))
        state.updateApp(faceTime) { $0.volume = 0.7 }
        state.setPinned(true, bundleID: "pinned")
        let id = state.profiles[0].id
        state.captureProfile(id: id)
        let profile = state.profiles[0]
        #expect(Set(profile.apps.keys) == [music, safari, faceTime, "pinned"])
        #expect(profile.name == "Work")
        #expect(profile.outputUID == "speakers")
        #expect(state.activeProfileID == id)
    }

    @Test func renameAndDelete() {
        let state = Launch(directory).state
        let id = state.profiles[0].id
        state.activateProfile(id: id)
        state.renameProfile(id: id, name: "Office", symbolName: "building")
        #expect(state.profiles[0].name == "Office")
        #expect(state.profiles[0].symbolName == "building")
        #expect(state.activeProfileID == id)
        state.deleteProfile(id: id)
        #expect(state.activeProfileID == nil)
        #expect(state.profiles.count == 2)
    }


    @Test func defaultStoresWriteNothing() {
        let state = AppState(
            devices: PreviewDeviceController(), processes: PreviewProcessController(), meter: PreviewInputMeter()
        )
        state.start()
        state.updateApp(music) { $0.volume = 0.1 }
        state.stop()
        #expect(state.profiles.count == 3)
        #expect(AppStores.inMemory().memory.settings(for: music) == .neutral)
    }
}
