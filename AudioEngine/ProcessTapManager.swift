import CoreAudio
import Foundation
import Observation

/// Lists the apps that can play audio and keeps one tap for each app whose settings are not neutral.
@MainActor @Observable
final class ProcessTapManager: ProcessAudioControlling {
    private(set) var apps: [AudioApp] = []
    private(set) var permission = CapturePermission.unknown
    private(set) var failures: [String: String] = [:]

    static let permissionMessage = "Allow TuneBar to record system audio in System Settings › Privacy & Security."

    /// What the worker should have in place for one app.
    private struct Plan: Equatable {
        var spec: TapSpec
        var isActive: Bool
    }

    private struct Failure {
        var plan: Plan?
        var attempts: Int
    }

    private struct Entry {
        var settings: AppAudioSettings
        let control: DSPControl
        var applied: Plan?
        var isBusy = false
        var failure: Failure?
        /// When the app stopped playing.
        var idleSince: ContinuousClock.Instant?
    }

    private struct RunningApp {
        var identity: ProcessIdentity
        var processes: [AudioObjectID] = []
        var isPlaying = false
    }

    @ObservationIgnored private let hardware: any ProcessHardware
    @ObservationIgnored private let authorization: any CaptureAuthorizing
    @ObservationIgnored private let worker: TapWorker
    @ObservationIgnored private let idleGrace: Duration
    @ObservationIgnored private let retryDelay: Duration

    @ObservationIgnored private var isRunning = false
    /// Results of work started before the last `stop()` are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var entries: [String: Entry] = [:]
    @ObservationIgnored private var running: [String: RunningApp] = [:]
    @ObservationIgnored private var everPlayed: Set<String> = []
    @ObservationIgnored private var outputs: Set<String> = []
    @ObservationIgnored private var defaultOutput: String?
    @ObservationIgnored private var isRequestingPermission = false

    convenience init() {
        self.init(
            hardware: CoreAudioProcessHardware(), authorization: SystemCaptureAuthorization(), factory: CoreAudioTapFactory()
        )
    }

    /// - Parameters:
    ///   - idleGrace: How long a tap keeps running after its app went quiet, before the device may sleep.
    ///   - retryDelay: A device that has just connected may refuse the first attempt.
    init(
        hardware: any ProcessHardware, authorization: any CaptureAuthorizing, factory: any TapFactory,
        idleGrace: Duration = .seconds(30), retryDelay: Duration = .milliseconds(500)
    ) {
        self.hardware = hardware
        self.authorization = authorization
        worker = TapWorker(factory: factory)
        self.idleGrace = idleGrace
        self.retryDelay = retryDelay
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        permission = authorization.status
        hardware.startObserving { [weak self] event in self?.handle(event) }
        refresh()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        hardware.stopObserving()
        dropAllTaps()
        failures = [:]
        apps = []
        running = [:]
    }

    func apply(_ settings: AppAudioSettings, to bundleID: String) {
        let settings = settings.clamped
        if entries[bundleID] == nil {
            guard !settings.isNeutral else { return }
            entries[bundleID] = Entry(settings: settings, control: DSPControl(settings))
            publishApps()
        } else {
            entries[bundleID]?.settings = settings
            entries[bundleID]?.control.update(settings)
        }
        reconcile(bundleID)
    }

    // MARK: Events

    private func handle(_ event: ProcessHardwareEvent) {
        guard isRunning else { return }
        if event == .restarted { dropAllTaps() }
        refresh()
    }

    private func dropAllTaps() {
        generation += 1
        worker.closeAll()
        for bundleID in entries.keys {
            entries[bundleID]?.applied = nil
            entries[bundleID]?.isBusy = false
            entries[bundleID]?.failure = nil
        }
    }

    private func refresh() {
        var found: [String: RunningApp] = [:]
        for process in hardware.processes() {
            var app = found[process.identity.bundleID] ?? RunningApp(identity: process.identity)
            app.processes.append(process.objectID)
            app.isPlaying = app.isPlaying || process.isPlaying
            found[process.identity.bundleID] = app
        }
        for bundleID in found.keys { found[bundleID]?.processes.sort() }
        running = found
        everPlayed.formUnion(found.filter(\.value.isPlaying).keys)

        let connected = hardware.outputDeviceUIDs()
        let isNewDeviceSet = connected != outputs
        outputs = connected
        defaultOutput = hardware.defaultOutputUID()

        publishApps()
        for bundleID in entries.keys {
            if isNewDeviceSet { entries[bundleID]?.failure = nil }
            updateIdle(bundleID)
            reconcile(bundleID)
        }
    }

    private func publishApps() {
        let listed = running.values
            .filter {
                $0.identity.isRegularApp || everPlayed.contains($0.identity.bundleID) || entries[$0.identity.bundleID] != nil
            }
            .map { AudioApp(bundleID: $0.identity.bundleID, name: $0.identity.name, isPlaying: $0.isPlaying) }
            .sorted { ($0.name.lowercased(), $0.bundleID) < ($1.name.lowercased(), $1.bundleID) }
        if listed != apps { apps = listed }
    }

    // MARK: Taps

    /// The device an app should play on, or `nil` if it needs no tap.
    static func target(for settings: AppAudioSettings, connected: Set<String>, defaultOutput: String?) -> String? {
        var effective = settings
        if let wanted = settings.outputDeviceUID, !connected.contains(wanted) { effective.outputDeviceUID = nil }
        return effective.isNeutral ? nil : effective.outputDeviceUID ?? defaultOutput
    }

    private func plan(for bundleID: String, _ entry: Entry) -> Plan? {
        guard let app = running[bundleID],
              let device = Self.target(for: entry.settings, connected: outputs, defaultOutput: defaultOutput) else { return nil }
        let isActive = app.isPlaying || entry.idleSince.map { $0.duration(to: .now) < idleGrace } ?? false
        return Plan(spec: TapSpec(processes: app.processes, deviceUID: device), isActive: isActive)
    }

    /// Brings one app's tap in line with its settings. Safe to call at any time.
    /// A plan that failed is not tried again until it changes, unless this is a scheduled retry.
    private func reconcile(_ bundleID: String, isRetry: Bool = false) {
        guard isRunning, let entry = entries[bundleID], !entry.isBusy else { return }
        var plan = plan(for: bundleID, entry)
        if plan != nil, !isPermitted() {
            plan = nil
            if permission == .denied { report(Self.permissionMessage, for: bundleID) }
        } else if plan == nil {
            entries[bundleID]?.failure = nil
            report(nil, for: bundleID)
        }

        guard plan != entry.applied else {
            if plan == nil, entry.settings.isNeutral { entries[bundleID] = nil }
            return
        }
        guard plan == nil || isRetry || plan != entry.failure?.plan else { return }

        entries[bundleID]?.isBusy = true
        let generation = generation
        worker.move(bundleID, to: plan?.spec, isActive: plan?.isActive ?? false, control: entry.control) { [weak self] error in
            self?.finish(bundleID, plan, error, generation: generation)
        }
    }

    private func finish(_ bundleID: String, _ plan: Plan?, _ error: CoreAudioError?, generation: Int) {
        guard generation == self.generation, var entry = entries[bundleID] else { return }
        entry.isBusy = false
        if let error {
            let attempts = entry.failure?.plan == plan ? (entry.failure?.attempts ?? 0) + 1 : 1
            entry.applied = nil
            entry.failure = Failure(plan: plan, attempts: attempts)
            report("TuneBar could not control this app: failed to \(error.operation) (\(error.status)).", for: bundleID)
            if attempts < 3 { retry(bundleID, plan) }
        } else {
            entry.applied = plan
            entry.failure = nil
            if plan != nil { report(nil, for: bundleID) }
        }
        entries[bundleID] = entry
        // Settings or devices may have changed meanwhile.
        reconcile(bundleID)
    }

    private func retry(_ bundleID: String, _ plan: Plan?) {
        Task { [weak self, retryDelay] in
            try? await Task.sleep(for: retryDelay)
            guard let self, entries[bundleID]?.failure?.plan == plan else { return }
            reconcile(bundleID, isRetry: true)
        }
    }

    private func updateIdle(_ bundleID: String) {
        guard let entry = entries[bundleID] else { return }
        guard running[bundleID]?.isPlaying == false else {
            entries[bundleID]?.idleSince = nil
            return
        }
        guard entry.idleSince == nil, entry.applied?.isActive == true else { return }
        entries[bundleID]?.idleSince = .now
        Task { [weak self, idleGrace] in
            try? await Task.sleep(for: idleGrace)
            self?.reconcile(bundleID)
        }
    }

    private func report(_ message: String?, for bundleID: String) {
        if failures[bundleID] != message { failures[bundleID] = message }
    }

    /// Asks the user the first time a tap is needed. Until they agree no tap is made, since it would be silent.
    private func isPermitted() -> Bool {
        let status = authorization.status
        if permission != status { permission = status }
        if status == .unknown, !isRequestingPermission {
            isRequestingPermission = true
            authorization.request { [weak self] in
                guard let self else { return }
                isRequestingPermission = false
                permission = authorization.status
                // Still unknown means the prompt could not be shown; asking again would loop.
                if permission != .unknown { for bundleID in entries.keys { reconcile(bundleID) } }
            }
        }
        return status == .granted
    }

    /// For tests: waits until no tap is being changed.
    func settle() async {
        while entries.values.contains(where: \.isBusy) { try? await Task.sleep(for: .milliseconds(1)) }
    }
}
