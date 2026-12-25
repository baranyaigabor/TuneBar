import Foundation

// The boundary between the app and the Control Center extension. Compiled into both.
// The app owns the snapshot; the extension only reads it and sends commands.

struct SharedProfile: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var symbolName: String
}

struct SharedSnapshot: Codable, Equatable, Sendable {
    var isMicMuted = false
    var isMicLockEnabled = false
    var profiles: [SharedProfile] = []
    var activeProfileID: UUID?
}

enum SharedCommand: Codable, Equatable, Sendable {
    case setMicMuted(Bool)
    case setMicLock(Bool)
    case switchProfile(UUID)
}

/// Darwin notification names. They carry no payload; read the store after receiving one.
enum SharedSignal: String, Sendable {
    /// Extension to app: a command is waiting.
    case commandPosted = "com.baranyaigabor.tunebar.command"
    /// App to extension: the snapshot changed.
    case snapshotChanged = "com.baranyaigabor.tunebar.snapshot"
}

/// `ControlWidget` kinds, used by the extension to register and by the app to reload.
enum SharedControlKind {
    static let micMute = "com.baranyaigabor.tunebar.controls.mic-mute"
    static let micLock = "com.baranyaigabor.tunebar.controls.mic-lock"
    static let profile = "com.baranyaigabor.tunebar.controls.profile"
}

/// Skeleton: signatures are the contract, bodies belong to the persistence module.
struct SharedGroupStore: Sendable {
    /// `nil` directory means the App Group container; tests pass a temporary directory.
    init(directory: URL? = nil) {}

    func loadSnapshot() -> SharedSnapshot { SharedSnapshot() }
    func saveSnapshot(_ snapshot: SharedSnapshot) throws {}
    /// Stores the command, then posts `SharedSignal.commandPosted`.
    func send(_ command: SharedCommand) throws {}
    /// Returns waiting commands oldest first and removes them.
    func drainCommands() -> [SharedCommand] { [] }
}
