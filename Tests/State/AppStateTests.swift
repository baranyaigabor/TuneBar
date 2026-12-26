import Foundation
import Observation
import Testing

@MainActor @Suite struct AppStateTests {
    @Test func turningTheLockOnHoldsTheMicrophoneInUse() {
        let state = AppState.preview()
        state.selectInput(uid: "usb")
        state.setMicLock(MicLockConfiguration(isEnabled: true))
        #expect(state.micLock.inputUID == "usb")
        // Holding the Bluetooth microphone would defeat the purpose.
        state.setMicLock(MicLockConfiguration())
        state.selectInput(uid: "airpods")
        state.setMicLock(MicLockConfiguration(isEnabled: true))
        #expect(state.micLock.inputUID == nil)
    }

    @Test func choosingAMicrophoneMovesTheLock() {
        let state = AppState.preview()
        state.setMicLock(MicLockConfiguration(isEnabled: true, inputUID: "mic"))
        state.selectInput(uid: "usb")
        #expect(state.inputUID == "usb")
        #expect(state.micLock == MicLockConfiguration(isEnabled: true, inputUID: "usb"))
    }

    @Test func choosingABluetoothMicrophoneTurnsTheLockOff() {
        let state = AppState.preview()
        state.setMicLock(MicLockConfiguration(isEnabled: true, inputUID: "mic"))
        state.selectInput(uid: "airpods")
        #expect(state.inputUID == "airpods")
        #expect(state.micLock == MicLockConfiguration(isEnabled: false, inputUID: "mic"))
    }

    @Test func aRowStaysForAMomentAfterItsAppStops() async {
        let processes = PreviewProcessController()
        let state = AppState(
            devices: PreviewDeviceController(), processes: processes, meter: PreviewInputMeter(), lingerTime: .milliseconds(80)
        )
        state.start()
        let index = processes.apps.firstIndex { $0.bundleID == music }!
        processes.apps[index].isPlaying = false
        #expect(state.mixerApps.map(\.id).contains(music))
        await eventually { !state.mixerApps.map(\.id).contains(music) }
        processes.apps[index].isPlaying = true
        #expect(state.mixerApps.map(\.id).contains(music))
        state.stop()
    }

    private let directory: TemporaryDirectory
    init() throws { directory = try TemporaryDirectory() }

    // MARK: Start and stop

    @Test func relaunchRestoresEverythingInTheEngine() {
        let first = Launch(directory)
        let priorities = DevicePriorities(outputs: ["usb", "airpods", "speakers"], inputs: ["mic", "usb", "airpods"])
        let lock = MicLockConfiguration(isEnabled: true, inputUID: "usb")
        first.state.setPriorities(priorities)
        first.state.setAutoSwitchEnabled(false)
        first.state.setMicLock(lock)
        first.state.updateApp(music) { $0.volume = 1.5; $0.outputDeviceUID = "airpods" }
        first.state.stop()

        let second = Launch(directory)
        #expect(second.devices.priorities == priorities)
        #expect(!second.devices.isAutoSwitchEnabled)
        #expect(second.devices.micLock == lock)
        #expect(second.processes.applied == [music: AppAudioSettings(volume: 1.5, outputDeviceUID: "airpods")])
        #expect(second.state.appSettings(for: music).volume == 1.5)
    }

    @Test func startAndStopCanRepeat() {
        let launch = Launch(directory)
        launch.state.updateApp(music) { $0.volume = 0.3 }
        launch.state.start()
        launch.state.stop()
        launch.state.stop()
        #expect(launch.processes.applied.isEmpty)
        launch.state.start()
        #expect(launch.processes.applied[music]?.volume == 0.3)
    }

    @Test func routeToADisconnectedDeviceIsKept() {
        let first = Launch(directory)
        first.state.updateApp(music) { $0.outputDeviceUID = "airpods" }
        first.state.stop()
        let second = Launch(directory) { $0.devices.devices.removeAll { $0.uid == "airpods" } }
        #expect(second.processes.applied[music]?.outputDeviceUID == "airpods")
        #expect(second.state.appSettings(for: music).outputDeviceUID == "airpods")
    }

    // MARK: Devices

    @Test func firstLaunchKeepsTheCurrentDevicesOnTop() {
        let launch = Launch(directory) {
            $0.devices.priorities = DevicePriorities()
            $0.devices.defaultOutputUID = "usb"
        }
        #expect(launch.state.priorities.outputs == ["usb", "speakers", "airpods"])
        #expect(launch.state.priorities.inputs == ["mic", "airpods", "usb"])
    }

    @Test func newDevicesJoinTheEndAndKeepTheirNameAfterwards() async {
        let first = Launch(directory)
        let headset = AudioDevice(uid: "headset", name: "Headset", transport: .usb, hasOutput: true, hasInput: true)
        first.devices.devices.insert(headset, at: 0)
        await eventually { first.state.priorities.outputs.last == "headset" }
        #expect(first.state.priorities.outputs == ["airpods", "usb", "speakers", "headset"])
        #expect(first.state.priorities.inputs == ["usb", "mic", "airpods", "headset"])

        first.devices.devices.removeFirst()
        #expect(first.state.knownDevices.contains(headset))
        first.state.stop()

        let second = Launch(directory)
        #expect(second.state.knownDevices.contains(headset))
        #expect(!second.state.outputs.contains(headset))
        #expect(second.state.priorities.outputs.last == "headset")
    }

    @Test func reconnectingKeepsThePlaceAndUpdatesTheName() async {
        let launch = Launch(directory)
        let index = launch.devices.devices.firstIndex { $0.uid == "airpods" }!
        var airpods = launch.devices.devices.remove(at: index)
        await Task.yield()
        airpods.name = "Renamed"
        launch.devices.devices.append(airpods)
        #expect(launch.state.knownDevices.first { $0.uid == "airpods" }?.name == "Renamed")
        // The new name is also what is remembered.
        await Task.yield()
        launch.state.stop()
        let next = Launch(directory) { $0.devices.devices.removeAll { $0.uid == "airpods" } }
        #expect(next.state.knownDevices.first { $0.uid == "airpods" }?.name == "Renamed")
        #expect(launch.state.knownDevices.filter { $0.uid == "airpods" }.count == 1)
        #expect(launch.state.priorities.outputs == ["airpods", "usb", "speakers"])
    }

    @Test func onlyADisconnectedDeviceCanBeForgotten() {
        let launch = Launch(directory)
        launch.state.forgetDevice(uid: "airpods")
        #expect(launch.state.priorities.outputs.contains("airpods"))
        launch.devices.devices.removeAll { $0.uid == "airpods" }
        launch.state.forgetDevice(uid: "airpods")
        #expect(!launch.state.knownDevices.contains { $0.uid == "airpods" })
        #expect(!launch.state.priorities.outputs.contains("airpods") && !launch.state.priorities.inputs.contains("airpods"))
    }

    // MARK: Mixer

    @Test func pinnedAppShowsWhileNotRunningEvenAfterARelaunch() {
        let first = Launch(directory)
        first.state.setPinned(true, bundleID: safari)
        first.state.stop()

        let second = Launch(directory) { $0.processes.apps.removeAll { $0.bundleID == safari } }
        #expect(second.state.mixerApps.map(\.id) == [safari, music])
        #expect(second.state.mixerApps[0] == MixerApp(
            app: AudioApp(bundleID: safari, name: "Safari", isPlaying: false), settings: .neutral, isPinned: true
        ))
    }

    @Test func mixerSortsPinnedFirstThenByName() {
        let launch = Launch(directory) {
            $0.processes.apps = [("z", "Zoom"), ("b", "beta"), ("a", "Alpha"), ("y", "Yoga")].map {
                AudioApp(bundleID: $0.0, name: $0.1, isPlaying: true)
            }
        }
        launch.state.setPinned(true, bundleID: "z")
        launch.state.setPinned(true, bundleID: "y")
        #expect(launch.state.mixerApps.map(\.id) == ["y", "z", "a", "b"])
    }

    @Test func hiddenAppLeavesTheMixerAndCanComeBack() {
        let first = Launch(directory)
        first.state.setHidden(true, bundleID: music)
        #expect(!first.state.mixerApps.map(\.id).contains(music))
        first.state.stop()

        let second = Launch(directory) { $0.processes.apps = [] }
        #expect(second.state.hiddenApps == [AudioApp(bundleID: music, name: "Music", isPlaying: false)])
        second.state.setHidden(false, bundleID: music)
        #expect(second.state.hiddenApps.isEmpty)
    }

    @Test func menuBarIconChoiceSurvivesARelaunch() throws {
        let directory = try TemporaryDirectory()
        let first = Launch(directory)
        #expect(first.state.showsMenuBarIcon)
        first.state.setShowsMenuBarIcon(false)
        first.state.stop()
        #expect(!Launch(directory).state.showsMenuBarIcon)
    }

    /// `MenuBarExtra` writes the value back on every update; a change report then would never end.
    @Test func writingTheSameMenuBarIconChoiceReportsNoChange() {
        let state = AppState.preview()
        let changes = Counter()
        withObservationTracking { _ = state.showsMenuBarIcon } onChange: { changes.increment() }
        state.setShowsMenuBarIcon(true)
        #expect(changes.value == 0)
        state.setShowsMenuBarIcon(false)
        #expect(changes.value == 1)
    }
}
