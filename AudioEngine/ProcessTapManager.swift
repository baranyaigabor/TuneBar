import CoreAudio
import Foundation
import Observation
import os

/// Lists the apps that can play audio and keeps one tap for each app whose settings are not neutral.
@MainActor @Observable
final class ProcessTapManager: ProcessAudioControlling {
    private(set) var apps: [AudioApp] = []
    private(set) var permission = CapturePermission.unknown
    private(set) var failures: [String: String] = [:]

    static let permissionMessage = "Allow TuneBar to record system audio in System Settings › Privacy & Security."

    static let failureMessage = "TuneBar can’t control this app right now."
    private static let logger = Logger(subsystem: "com.baranyaigabor.tunebar", category: "taps")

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
        /// When the settings became neutral while a tap was in place.
        var neutralSince: ContinuousClock.Instant?
        var revision = 0
        /// The session in place no longer plays reliably.
        var isBroken = false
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
    @ObservationIgnored private let removalDelay: Duration
    private static let maximumAttempts = 3

    @ObservationIgnored private var isRunning = false
    /// Results of work started before the last `stop()` are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var entries: [String: Entry] = [:]
    @ObservationIgnored private var running: [String: RunningApp] = [:]
    @ObservationIgnored private var everPlayed: Set<String> = []
    @ObservationIgnored private var outputs: Set<String> = []
    @ObservationIgnored private var defaultOutput: String?
    @ObservationIgnored private var isRequestingPermission = false
    @ObservationIgnored private var lastPermissionCheck: ContinuousClock.Instant?
    @ObservationIgnored private var rebuilds: Set<String> = []
    @ObservationIgnored private var rebuildLimiters: [String: CorrectionLimiter] = [:]

    convenience init() {
        self.init(
            hardware: CoreAudioProcessHardware(), authorization: SystemCaptureAuthorization(), factory: CoreAudioTapFactory()
        )
    }

    /// - Parameters:
    ///   - idleGrace: How long a tap keeps running after its app went quiet, before the device may sleep.
    ///     Long, because the start of the next sound is lost while the device wakes up.
    ///   - retryDelay: A device that has just connected may refuse the first attempt.
    ///   - removalDelay: How long a tap outlives a return to neutral settings, so dragging a slider
    ///     across 100% does not interrupt the sound.
    init(
        hardware: any ProcessHardware, authorization: any CaptureAuthorizing, factory: any TapFactory,
        idleGrace: Duration = .seconds(300), retryDelay: Duration = .milliseconds(500),
        removalDelay: Duration = .seconds(2)
    ) {
        self.hardware = hardware
        self.authorization = authorization
        worker = TapWorker(factory: factory)
        self.idleGrace = idleGrace
        self.retryDelay = retryDelay
        self.removalDelay = removalDelay
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        readPermission()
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
            if !settings.isNeutral { entries[bundleID]?.neutralSince = nil }
        }
        reconcile(bundleID)
    }

    // MARK: Events

    private func handle(_ event: ProcessHardwareEvent) {
        guard isRunning else { return }
        switch event {
        case .changed: refresh()
        case .tapBroken(let bundleID): rebuildSoon(bundleID)
        case .restarted:
            dropAllTaps()
            refresh()
        }
    }

    /// Waits a moment, because these changes come in bursts, and slows down if rebuilding does not help.
    private func rebuildSoon(_ bundleID: String) {
        guard entries[bundleID]?.applied != nil, rebuilds.insert(bundleID).inserted else { return }
        entries[bundleID]?.isBroken = true
        let mayHurry = rebuildLimiters[bundleID, default: CorrectionLimiter()].allow()
        Task { [weak self] in
            try? await Task.sleep(for: mayHurry ? .milliseconds(50) : CorrectionLimiter.window)
            guard let self else { return }
            rebuilds.remove(bundleID)
            guard entries[bundleID]?.isBroken == true else { return }
            entries[bundleID]?.revision += 1
            reconcile(bundleID)
        }
    }

    private func dropAllTaps() {
        generation += 1
        worker.closeAll()
        for bundleID in entries.keys {
            hardware.watch([], for: bundleID)
            entries[bundleID]?.isBroken = false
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
        return Plan(
            spec: TapSpec(processes: app.processes, deviceUID: device, revision: entry.revision), isActive: isActive
        )
    }

    /// True while a tap that is no longer needed should stay a little longer. It passes the sound through unchanged.
    private func outlivesNeutral(_ bundleID: String, _ entry: Entry) -> Bool {
        guard entry.settings.isNeutral, !entry.isBroken, running[bundleID] != nil,
              let device = entry.applied?.spec.deviceUID, device == defaultOutput, outputs.contains(device) else { return false }
        if let since = entry.neutralSince { return since.duration(to: .now) < removalDelay }
        guard removalDelay > .zero else { return false }
        entries[bundleID]?.neutralSince = .now
        Task { [weak self, removalDelay] in
            try? await Task.sleep(for: removalDelay)
            self?.reconcile(bundleID)
        }
        return true
    }

    /// Once every attempt to replace a dead tap has failed, hearing the app at its original volume beats
    /// not hearing it at all, unless the user muted it.
    private func releaseDeadTap(_ bundleID: String, _ entry: Entry) {
        guard let applied = entry.applied, let failure = entry.failure, failure.attempts >= Self.maximumAttempts,
              !entry.settings.isMuted, entry.isBroken || !outputs.contains(applied.spec.deviceUID) else { return }
        entries[bundleID]?.isBusy = true
        let generation = generation
        worker.move(bundleID, to: nil, isActive: false, control: entry.control) { [weak self] _ in
            guard let self, generation == self.generation else { return }
            hardware.watch([], for: bundleID)
            entries[bundleID]?.isBusy = false
            entries[bundleID]?.applied = nil
            entries[bundleID]?.isBroken = false
            reconcile(bundleID)
        }
    }

    /// Brings one app's tap in line with its settings. Safe to call at any time.
    /// A plan that failed is not tried again until it changes, unless this is a scheduled retry.
    private func reconcile(_ bundleID: String, isRetry: Bool = false) {
        guard isRunning, let entry = entries[bundleID], !entry.isBusy else { return }
        var plan = plan(for: bundleID, entry)
        if plan != nil, !isPermitted(isTapped: entry.applied != nil) {
            plan = nil
            if permission == .denied { report(Self.permissionMessage, for: bundleID) }
        } else if plan == nil {
            if outlivesNeutral(bundleID, entry) { return }
            entries[bundleID]?.failure = nil
            report(nil, for: bundleID)
        }

        guard plan != entry.applied else {
            if plan == nil, entry.settings.isNeutral { entries[bundleID] = nil }
            return
        }
        guard plan == nil || isRetry || plan != entry.failure?.plan else {
            releaseDeadTap(bundleID, entry)
            return
        }

        entries[bundleID]?.isBusy = true
        let generation = generation
        worker.move(bundleID, to: plan?.spec, isActive: plan?.isActive ?? false, control: entry.control) { [weak self] outcome in
            self?.finish(bundleID, plan, outcome, generation: generation)
        }
    }

    private func finish(_ bundleID: String, _ plan: Plan?, _ outcome: TapOutcome, generation: Int) {
        guard generation == self.generation, var entry = entries[bundleID] else { return }
        entry.isBusy = false
        if case .failed(let error) = outcome {
            // The previous session stays, so `applied` does too.
            let attempts = entry.failure?.plan == plan ? (entry.failure?.attempts ?? 0) + 1 : 1
            entry.failure = Failure(plan: plan, attempts: attempts)
            Self.logger.error("Failed to \(error.operation, privacy: .public): \(error.status)")
            report(Self.failureMessage, for: bundleID)
            if attempts < Self.maximumAttempts { retry(bundleID, plan) }
        } else {
            entry.applied = plan
            entry.failure = nil
            switch outcome {
            case .opened(let watches):
                entry.isBroken = false
                hardware.watch(watches, for: bundleID)
            case .closed:
                entry.isBroken = false
                entry.neutralSince = nil
                hardware.watch([], for: bundleID)
            case .adjusted, .failed: break
            }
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
    /// Asking macOS takes several milliseconds, too long for every step of a slider drag.
    private func isPermitted(isTapped: Bool) -> Bool {
        let isRecent = lastPermissionCheck.map { $0.duration(to: .now) < .seconds(1) } ?? false
        if !isRecent, !(isTapped && permission == .granted) { readPermission() }
        if permission == .unknown, !isRequestingPermission {
            isRequestingPermission = true
            authorization.request { [weak self] in
                guard let self else { return }
                isRequestingPermission = false
                readPermission()
                // Still unknown means the prompt could not be shown; asking again would loop.
                if permission != .unknown { for bundleID in entries.keys { reconcile(bundleID) } }
            }
        }
        return permission == .granted
    }

    func retry(_ bundleID: String) {
        guard entries[bundleID]?.failure != nil else { return }
        entries[bundleID]?.failure = nil
        reconcile(bundleID)
    }

    func refreshPermission() {
        guard isRunning else { return }
        let previous = permission
        readPermission()
        if permission != previous { for bundleID in entries.keys { reconcile(bundleID) } }
    }

    private func readPermission() {
        lastPermissionCheck = .now
        let status = authorization.status
        if permission != status { permission = status }
    }

    /// For tests: waits until no tap is being changed.
    func settle() async {
        while entries.values.contains(where: \.isBusy) { try? await Task.sleep(for: .milliseconds(1)) }
    }
}
