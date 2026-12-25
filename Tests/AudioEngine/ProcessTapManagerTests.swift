import CoreAudio
import Foundation
import Synchronization
import Testing

@MainActor
private final class FakeHardware: ProcessHardware {
    var list: [AudioProcess] = []
    var outputs: Set<String> = ["speakers", "usb"]
    var defaultOutput: String? = "speakers"
    private var handler: ((ProcessHardwareEvent) -> Void)?

    func processes() -> [AudioProcess] { list }
    func outputDeviceUIDs() -> Set<String> { outputs }
    func defaultOutputUID() -> String? { defaultOutput }
    func startObserving(_ handler: @escaping (ProcessHardwareEvent) -> Void) { self.handler = handler }
    func stopObserving() { handler = nil }
    func send(_ event: ProcessHardwareEvent = .changed) { handler?(event) }

    func add(_ objectID: AudioObjectID, _ bundleID: String, isPlaying: Bool = true, isRegularApp: Bool = true) {
        let identity = ProcessIdentity(bundleID: bundleID, name: bundleID.uppercased(), isRegularApp: isRegularApp)
        list.append(AudioProcess(objectID: objectID, identity: identity, isPlaying: isPlaying))
    }
}

@MainActor
private final class FakeAuthorization: CaptureAuthorizing {
    var status: CapturePermission
    var requests = 0
    private var completion: (@MainActor () -> Void)?

    init(_ status: CapturePermission) { self.status = status }
    func request(_ completion: @escaping @MainActor () -> Void) {
        requests += 1
        self.completion = completion
    }
    func answer(_ status: CapturePermission) {
        self.status = status
        completion?()
    }
}

/// Records what happens to every session. Session numbers count from 1.
private final class FakeFactory: TapFactory {
    enum Event: Equatable {
        case open(Int, [AudioObjectID], String, isActive: Bool)
        case processes(Int, [AudioObjectID])
        case active(Int, Bool)
        case close(Int)
        case failedOpen
    }
    struct State {
        var events: [Event] = []
        var opened = 0
        var failingOpens = 0
        var rejectsProcessChanges = false
    }
    let state = Mutex(State())

    func open(_ spec: TapSpec, control: DSPControl, isActive: Bool) throws -> any TapSession {
        try state.withLock { state in
            guard state.failingOpens == 0 else {
                state.failingOpens -= 1
                state.events.append(.failedOpen)
                throw CoreAudioError(operation: "create the tap", status: -50)
            }
            state.opened += 1
            state.events.append(.open(state.opened, spec.processes, spec.deviceUID, isActive: isActive))
            return Session(number: state.opened, factory: self)
        }
    }

    private final class Session: TapSession {
        let number: Int
        let factory: FakeFactory
        init(number: Int, factory: FakeFactory) { (self.number, self.factory) = (number, factory) }

        func setProcesses(_ processes: [AudioObjectID]) throws {
            try factory.state.withLock {
                if $0.rejectsProcessChanges { throw CoreAudioError(operation: "set property", status: -50) }
                $0.events.append(.processes(number, processes))
            }
        }
        func setActive(_ isActive: Bool) { factory.state.withLock { $0.events.append(.active(number, isActive)) } }
        func close() { factory.state.withLock { $0.events.append(.close(number)) } }
    }
}

@MainActor
@Suite struct ProcessTapManagerTests {
    private let hardware = FakeHardware()
    private let authorization = FakeAuthorization(.granted)
    private let factory = FakeFactory()

    private func makeManager(idleGrace: Duration = .seconds(60), authorization: FakeAuthorization? = nil) -> ProcessTapManager {
        let manager = ProcessTapManager(
            hardware: hardware, authorization: authorization ?? self.authorization, factory: factory,
            idleGrace: idleGrace, retryDelay: .milliseconds(5)
        )
        manager.start()
        return manager
    }

    /// Everything that happened since the last call.
    private func events(_ manager: ProcessTapManager) async -> [FakeFactory.Event] {
        await manager.settle()
        return factory.state.withLock { state in
            defer { state.events = [] }
            return state.events
        }
    }

    private func wait(until condition: () -> Bool) async {
        for _ in 0..<1_000 where !condition() { try? await Task.sleep(for: .milliseconds(2)) }
    }

    private let half = AppAudioSettings(volume: 0.5)

    // MARK: Listing

    @Test func helpersAreOneAppAndQuietAgentsAreHidden() {
        hardware.add(1, "browser", isPlaying: false)
        hardware.add(2, "browser", isPlaying: true)
        hardware.add(3, "agent", isPlaying: false, isRegularApp: false)
        let manager = makeManager()
        #expect(manager.apps == [AudioApp(bundleID: "browser", name: "BROWSER", isPlaying: true)])

        hardware.list[2].isPlaying = true
        hardware.send()
        #expect(manager.apps.map(\.bundleID) == ["agent", "browser"])
        // Once heard, it stays listed so it can still be adjusted.
        hardware.list[2].isPlaying = false
        hardware.send()
        #expect(manager.apps.first == AudioApp(bundleID: "agent", name: "AGENT", isPlaying: false))
    }

    // MARK: Tap lifecycle

    @Test func neutralAppsAreNeverTapped() async {
        hardware.add(1, "music")
        let manager = makeManager()
        manager.apply(.neutral, to: "music")
        #expect(await events(manager) == [])
    }

    @Test func oneTapCoversEveryProcessAndNeutralRemovesIt() async {
        hardware.add(9, "browser")
        hardware.add(4, "browser")
        let manager = makeManager()
        manager.apply(half, to: "browser")
        #expect(await events(manager) == [.open(1, [4, 9], "speakers", isActive: true)])
        manager.apply(.neutral, to: "browser")
        #expect(await events(manager) == [.close(1)])
    }

    @Test func soundChangesNeverTouchTheTap() async {
        hardware.add(1, "music")
        let manager = makeManager()
        manager.apply(half, to: "music")
        _ = await events(manager)
        for step in 0..<50 {
            manager.apply(AppAudioSettings(volume: Float(step) / 25, isMuted: step % 2 == 0, balance: 0.3, isMono: true), to: "music")
        }
        #expect(await events(manager) == [])
    }

    @Test func settingsForAClosedAppApplyWhenItStarts() async {
        let manager = makeManager()
        manager.apply(half, to: "music")
        #expect(await events(manager) == [])
        hardware.add(1, "music")
        hardware.send()
        #expect(await events(manager) == [.open(1, [1], "speakers", isActive: true)])
        hardware.list = []
        hardware.send()
        #expect(await events(manager) == [.close(1)])
    }

    @Test func aNewHelperJoinsTheExistingTap() async {
        hardware.add(1, "browser")
        let manager = makeManager()
        manager.apply(half, to: "browser")
        _ = await events(manager)
        hardware.add(2, "browser")
        hardware.send()
        #expect(await events(manager) == [.processes(1, [1, 2])])

        factory.state.withLock { $0.rejectsProcessChanges = true }
        hardware.add(3, "browser")
        hardware.send()
        #expect(await events(manager) == [.open(2, [1, 2, 3], "speakers", isActive: true), .close(1)])
    }

    @Test func stopDestroysEverythingAndStartRestoresIt() async {
        hardware.add(1, "music")
        hardware.add(2, "browser")
        let manager = makeManager()
        manager.apply(half, to: "music")
        manager.apply(half, to: "browser")
        // Without waiting: work still in flight must be cleaned up too.
        manager.stop()
        let first = await events(manager)
        #expect(first.filter { if case .open = $0 { true } else { false } }.count == 2)
        #expect(first.filter { if case .close = $0 { true } else { false } }.count == 2)
        manager.start()
        #expect(await events(manager).count == 2)
    }

    @Test func audioServerRestartRebuildsTheTap() async {
        hardware.add(1, "music")
        let manager = makeManager()
        manager.apply(half, to: "music")
        _ = await events(manager)
        hardware.list = []
        hardware.add(70, "music")
        hardware.send(.restarted)
        #expect(await events(manager) == [.close(1), .open(2, [70], "speakers", isActive: true)])
    }

    // MARK: Routing

    @Test func missingDeviceFallsBackAndReturns() async {
        hardware.add(1, "music")
        let manager = makeManager()
        manager.apply(AppAudioSettings(volume: 0.5, outputDeviceUID: "usb"), to: "music")
        #expect(await events(manager) == [.open(1, [1], "usb", isActive: true)])
        hardware.outputs = ["speakers"]
        hardware.send()
        #expect(await events(manager) == [.open(2, [1], "speakers", isActive: true), .close(1)])
        hardware.outputs = ["speakers", "usb"]
        hardware.send()
        #expect(await events(manager) == [.open(3, [1], "usb", isActive: true), .close(2)])
    }

    @Test func onlyFollowersMoveWithTheDefaultOutput() async {
        hardware.add(1, "follower")
        hardware.add(2, "routed")
        let manager = makeManager()
        manager.apply(half, to: "follower")
        _ = await events(manager)
        manager.apply(AppAudioSettings(outputDeviceUID: "speakers"), to: "routed")
        _ = await events(manager)
        hardware.defaultOutput = "usb"
        hardware.send()
        #expect(await events(manager) == [.open(3, [1], "usb", isActive: true), .close(1)])
    }

    @Test func routingAloneNeedsNoTapWhileTheDeviceIsMissing() {
        let routed = AppAudioSettings(outputDeviceUID: "gone")
        #expect(ProcessTapManager.target(for: routed, connected: ["speakers"], defaultOutput: "speakers") == nil)
        #expect(ProcessTapManager.target(for: half, connected: [], defaultOutput: nil) == nil)
    }

    // MARK: Permission and failures

    @Test func nothingIsTappedUntilPermissionIsGranted() async {
        hardware.add(1, "music")
        let authorization = FakeAuthorization(.unknown)
        let manager = makeManager(authorization: authorization)
        #expect(authorization.requests == 0)
        manager.apply(half, to: "music")
        manager.apply(AppAudioSettings(volume: 0.4), to: "music")
        #expect(authorization.requests == 1)
        #expect(await events(manager) == [])
        authorization.answer(.granted)
        #expect(manager.permission == .granted)
        #expect(await events(manager) == [.open(1, [1], "speakers", isActive: true)])
        #expect(manager.failures.isEmpty)
    }

    @Test func deniedPermissionIsReportedAndLeavesTheAppAlone() async {
        hardware.add(1, "music")
        let manager = makeManager(authorization: FakeAuthorization(.denied))
        manager.apply(half, to: "music")
        #expect(await events(manager) == [])
        #expect(manager.permission == .denied)
        #expect(manager.failures == ["music": ProcessTapManager.permissionMessage])
        manager.apply(.neutral, to: "music")
        #expect(manager.failures.isEmpty)
    }

    @Test func aFailedTapIsRetriedThenLeftAlone() async {
        hardware.add(1, "music")
        factory.state.withLock { $0.failingOpens = 3 }
        let manager = makeManager()
        manager.apply(half, to: "music")
        await wait { factory.state.withLock { $0.events.count } == 3 }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(manager.failures["music"] != nil)
        // Dragging the slider must not hammer Core Audio.
        manager.apply(AppAudioSettings(volume: 0.7), to: "music")
        #expect(await events(manager) == [.failedOpen, .failedOpen, .failedOpen])
        // A new device is a new chance.
        hardware.outputs.insert("hdmi")
        hardware.send()
        #expect(await events(manager) == [.open(1, [1], "speakers", isActive: true)])
        #expect(manager.failures.isEmpty)
    }

    @Test func aFailedRebuildReleasesTheOldTap() async {
        hardware.add(1, "music")
        let manager = makeManager()
        manager.apply(half, to: "music")
        _ = await events(manager)
        factory.state.withLock { $0.failingOpens = 1 }
        hardware.defaultOutput = "usb"
        hardware.send()
        await wait { factory.state.withLock { $0.events.count } == 3 }
        #expect(await events(manager) == [.failedOpen, .close(1), .open(2, [1], "usb", isActive: true)])
    }

    // MARK: Idle

    @Test func aQuietAppStopsTheDeviceAndPlayingRestartsIt() async {
        hardware.add(1, "music")
        let manager = makeManager(idleGrace: .milliseconds(20))
        manager.apply(half, to: "music")
        _ = await events(manager)
        hardware.list[0].isPlaying = false
        hardware.send()
        #expect(await events(manager) == [])
        await wait { factory.state.withLock { !$0.events.isEmpty } }
        #expect(await events(manager) == [.active(1, false)])
        hardware.list[0].isPlaying = true
        hardware.send()
        #expect(await events(manager) == [.active(1, true)])
    }
}
