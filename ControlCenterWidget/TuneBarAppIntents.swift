import AppIntents
import AppKit
import OSLog

// MARK: Microphone

struct SetMicMutedIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Mute Microphone"
    static let isDiscoverable = false

    @Parameter(title: "Muted") var value: Bool

    func perform() async throws -> some IntentResult {
        let result = try await CommandDelivery.deliver(.setMicMuted(value))
        if value, let result, !result.canMuteMic { throw ControlError.microphoneCannotBeMuted }
        return .result()
    }
}

struct SetMicLockIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Mic Lock"
    static let isDiscoverable = false

    @Parameter(title: "Locked") var value: Bool

    func perform() async throws -> some IntentResult {
        try await CommandDelivery.deliver(.setMicLock(value))
        return .result()
    }
}

// MARK: Profiles

struct ProfileEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Profile"
    static let defaultQuery = ProfileQuery()

    let id: UUID
    let name: String
    let symbolName: String

    init(_ profile: SharedProfile) {
        id = profile.id
        name = profile.name
        symbolName = profile.symbolName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: .init(systemName: symbolName))
    }
}

struct ProfileQuery: EntityQuery {
    /// Deleted profiles are left out, which clears them from a control's configuration.
    func entities(for identifiers: [UUID]) async throws -> [ProfileEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [ProfileEntity] {
        SharedGroupStore().loadSnapshot().profiles.map(ProfileEntity.init)
    }
}

/// The configuration of one profile control.
struct SelectProfileIntent: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Profile"
    static let description: IntentDescription? = "Choose the profile this control switches to."
    static let isDiscoverable = false

    @Parameter(title: "Profile") var profile: ProfileEntity?
}

struct SwitchProfileIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Profile"
    static let isDiscoverable = false

    @Parameter(title: "Profile") var profile: ProfileEntity?

    init() {}
    init(profile: ProfileEntity?) { self.profile = profile }

    func perform() async throws -> some IntentResult {
        // The profile may have been deleted since the control was drawn.
        guard let id = profile?.id, SharedGroupStore().loadSnapshot().profiles.contains(where: { $0.id == id }) else {
            throw ControlError.profileUnavailable
        }
        try await CommandDelivery.deliver(.switchProfile(id))
        return .result()
    }
}

// MARK: Delivery

enum ControlError: Error, CustomLocalizedStringResourceConvertible {
    case profileUnavailable
    case appUnavailable
    case microphoneCannotBeMuted

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .profileUnavailable: "This profile no longer exists."
        case .appUnavailable: "TuneBar could not be opened."
        case .microphoneCannotBeMuted: "This microphone can’t be muted."
        }
    }
}

enum CommandDelivery {
    private static let log = Logger(subsystem: "com.baranyaigabor.tunebar.controls", category: "commands")

    /// Sends a command and waits until the app has published its effect.
    ///
    /// The system re-reads a control's value as soon as `perform()` returns. Returning before the
    /// app publishes would show the old state, so the toggle would flip back and then forward again.
    /// Returns `nil` if the app did not answer; the control then shows the real state.
    @discardableResult
    static func deliver(_ command: SharedCommand) async throws -> SharedSnapshot? {
        // Launch first: if that fails, no command is left behind to surprise the user later.
        try await launchAppIfNeeded()
        let result = try await SharedGroupStore().deliver(command)
        if result == nil { log.error("TuneBar did not answer in time") }
        return result
    }

    /// The published state, corrected for an app that quit without saying so.
    static func currentSnapshot() -> SharedSnapshot {
        var snapshot = SharedGroupStore().loadSnapshot()
        snapshot.isRunning = snapshot.isRunning && isAppRunning
        return snapshot
    }

    // The sandbox hides the app's Info.plist, but an extension's bundle ID always extends its app's.
    private static let appID = (Bundle.main.bundleIdentifier ?? "").split(separator: ".").dropLast().joined(separator: ".")

    private static var isAppRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: appID).isEmpty
    }

    /// Opens the app that contains this extension, in the background, unless it is already running.
    private static func launchAppIfNeeded() async throws {
        // TuneBar.app/Contents/PlugIns/ControlCenterWidget.appex
        let appURL = Bundle.main.bundleURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard !isAppRunning else { return }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
        } catch {
            // The full error may contain a path with the user's name.
            let error = error as NSError
            log.error("Could not open TuneBar: \(error.domain, privacy: .public) \(error.code, privacy: .public)")
            throw ControlError.appUnavailable
        }
    }
}
