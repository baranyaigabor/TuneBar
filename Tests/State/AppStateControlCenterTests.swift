import Foundation
import Testing

@MainActor @Suite struct AppStateControlCenterTests {
    private let directory: TemporaryDirectory
    init() throws { directory = try TemporaryDirectory() }

    @Test func snapshotIsPublishedAtStart() {
        let launch = Launch(directory) { $0.devices.isInputMuted = true }
        let snapshot = launch.shared.loadSnapshot()
        #expect(snapshot.isMicMuted)
        #expect(snapshot.profiles.map(\.name) == ["Work", "Gaming", "Music"])
        #expect(launch.reloads.value == 1)
    }

    @Test func changesOutsideTuneBarArePublished() async {
        let launch = Launch(directory)
        launch.devices.isInputMuted = true
        await eventually { launch.shared.loadSnapshot().isMicMuted }
        launch.devices.isInputMuted = false
        await eventually { !launch.shared.loadSnapshot().isMicMuted }
        #expect(launch.reloads.value == 3)
    }

    @Test func lockAndProfileChangesArePublished() async {
        let launch = Launch(directory)
        launch.state.setMicLock(MicLockConfiguration(isEnabled: true))
        await eventually { launch.shared.loadSnapshot().isMicLockEnabled }
        let id = launch.state.profiles[2].id
        launch.state.activateProfile(id: id)
        await eventually { launch.shared.loadSnapshot().activeProfileID == id }
        launch.state.renameProfile(id: id, name: "Hi-Fi", symbolName: "hifispeaker")
        await eventually { launch.shared.loadSnapshot().profiles.last?.name == "Hi-Fi" }
    }

    @Test func volumeChangesDoNotReloadControls() async throws {
        let launch = Launch(directory)
        launch.state.setOutputVolume(0.2)
        launch.state.updateApp(music) { $0.volume = 0.2 }
        try await Task.sleep(for: .milliseconds(30))
        #expect(launch.reloads.value == 1)
    }

    @Test func commandsWaitingAtLaunchRunInOrder() throws {
        let launch = Launch(directory, starts: false)
        try launch.shared.send(.setMicMuted(true), at: Date(timeIntervalSinceNow: -3600))
        try launch.shared.send(.setMicLock(true))
        try launch.shared.send(.setMicLock(false))
        try launch.shared.send(.switchProfile(launch.state.profiles[1].id))
        launch.state.start()
        #expect(!launch.state.isInputMuted)
        #expect(!launch.state.micLock.isEnabled)
        #expect(launch.state.activeProfileID == launch.state.profiles[1].id)
        #expect(launch.shared.loadSnapshot().activeProfileID == launch.state.activeProfileID)
    }

    @Test func commandSentWhileRunningIsHandled() async throws {
        let launch = Launch(directory)
        launch.state.setMicLock(MicLockConfiguration(isEnabled: false, inputUID: "usb"))
        try launch.shared.send(.setMicMuted(true))
        try launch.shared.send(.setMicLock(true))
        await eventually { launch.state.isInputMuted && launch.state.micLock.isEnabled }
        #expect(launch.state.micLock.inputUID == "usb")
        await eventually { launch.shared.loadSnapshot().isMicMuted }
    }

    @Test func theMenuOpensOnRequestAlsoRightAfterLaunch() async throws {
        let launch = Launch(directory, starts: false)
        let openings = Counter()
        launch.state.showMenu = { openings.increment() }
        try launch.shared.send(.showMenu)
        launch.state.start()
        #expect(openings.value == 1)
        let result = try await launch.shared.deliver(.showMenu)
        #expect(result != nil)
        #expect(openings.value == 2)
    }

    @Test func movingBetweenTheTwoPopoversKeepsTheMeterRunning() {
        let launch = Launch(directory)
        launch.state.setPopoverVisible(true, in: .controlCenter)
        // The new window can open before the old one reports that it closed.
        launch.state.setPopoverVisible(true, in: .menuBar)
        launch.state.setPopoverVisible(false, in: .controlCenter)
        #expect(launch.state.isPopoverVisible)
        #expect(launch.state.inputLevel != .silent)
        launch.state.setPopoverVisible(false, in: .menuBar)
        #expect(!launch.state.isPopoverVisible)
        #expect(launch.state.inputLevel == .silent)
    }

    @Test func commandWithNoEffectStillReloadsTheControl() async throws {
        let launch = Launch(directory)
        try launch.shared.send(.switchProfile(UUID()))
        // The control already shows the requested state; it must return to the real one.
        await eventually { launch.reloads.value == 2 }
    }

    @Test func stoppedAppIgnoresCommands() async throws {
        let launch = Launch(directory)
        launch.state.stop()
        try launch.shared.send(.setMicMuted(true))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!launch.state.isInputMuted)
        #expect(launch.shared.drainCommands().map(\.command) == [.setMicMuted(true)])
    }

    @Test func quittingTellsControlCenter() {
        let launch = Launch(directory)
        launch.state.setMicLock(MicLockConfiguration(isEnabled: true))
        #expect(launch.shared.loadSnapshot().isRunning)
        let reloads = launch.reloads.value
        launch.state.stop()
        #expect(!launch.shared.loadSnapshot().isRunning)
        #expect(launch.shared.loadSnapshot().isMicLockEnabled)
        #expect(launch.reloads.value == reloads + 1)
    }

    @Test func oppositeCommandsHandledTogetherAreBothConfirmed() throws {
        let launch = Launch(directory, starts: false)
        let ids = [try launch.shared.send(.setMicMuted(true)), try launch.shared.send(.setMicMuted(false))]
        launch.state.start()
        #expect(launch.shared.loadSnapshot().handledCommands == ids)
        #expect(!launch.state.isInputMuted)
    }

    @Test func aMicrophoneThatCannotBeMutedIsReported() {
        let launch = Launch(directory) { $0.devices.canMuteInput = false }
        #expect(!launch.shared.loadSnapshot().canMuteMic)
    }

    @Test func stateIsReleasedWhileObserving() async {
        weak var released: AppState?
        do {
            let launch = Launch(directory)
            released = launch.state
            launch.state.stop()
        }
        await eventually { released == nil }
    }
}
