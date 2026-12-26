import Foundation

// The boundary between the app and the Control Center extension. Compiled into both.
// The app owns the snapshot; the extension only reads it and sends commands.

struct SharedProfile: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var symbolName: String
}

struct SharedSnapshot: Codable, Equatable, Sendable {
    /// False once TuneBar has quit: nothing holds the lock any more and the mute state may be outdated.
    var isRunning = false
    var isMicMuted = false
    /// Some microphones have neither a mute nor a level control.
    var canMuteMic = true
    var isMicLockEnabled = false
    var profiles: [SharedProfile] = []
    var activeProfileID: UUID?
    /// The latest commands the app has carried out, whether or not they changed anything.
    var handledCommands: [UUID] = []
}

struct ReceivedCommand: Equatable, Identifiable, Sendable {
    var id: UUID
    var command: SharedCommand
}

enum SharedCommand: Codable, Equatable, Sendable {
    case setMicMuted(Bool)
    case setMicLock(Bool)
    case switchProfile(UUID)
    /// Opens the same menu as the menu bar icon.
    case showMenu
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
    /// Only opens the menu. It shows no state, so it never needs a reload.
    static let menu = "com.baranyaigabor.tunebar.controls.menu"
    static let stateful = [micMute, micLock, profile]
}

/// Files in the App Group container: one snapshot, and one file per command.
///
/// Every write is atomic and each command has its own file, so the app and the extension never
/// overwrite each other and a reader never sees half a file.
struct SharedGroupStore: Sendable {
    enum StoreError: Error {
        /// The App Group is missing from Info.plist or has no team prefix (unsigned build).
        case containerUnavailable
    }

    /// Older commands are dropped, so a mute tapped while TuneBar was closed does not fire at the next launch.
    static let commandLifetime: TimeInterval = 10

    private let directory: URL?

    /// `nil` directory means the App Group container; tests pass a temporary directory.
    init(directory: URL? = nil) {
        self.directory = directory ?? Self.appGroupDirectory
    }

    var isAvailable: Bool { directory != nil }

    /// Returns an empty snapshot if none was published yet or the file is malformed.
    func loadSnapshot() -> SharedSnapshot {
        guard let directory,
              let data = try? Data(contentsOf: Self.snapshotURL(in: directory)),
              let snapshot = try? JSONDecoder().decode(SharedSnapshot.self, from: data)
        else { return SharedSnapshot() }
        return snapshot
    }

    /// Stores the snapshot, then posts `SharedSignal.snapshotChanged`.
    func saveSnapshot(_ snapshot: SharedSnapshot) throws {
        guard let directory else { throw StoreError.containerUnavailable }
        try write(snapshot, to: Self.snapshotURL(in: directory))
        SharedSignal.snapshotChanged.post()
    }

    /// Stores the command, then posts `SharedSignal.commandPosted`.
    @discardableResult
    func send(_ command: SharedCommand, at date: Date = Date()) throws -> UUID {
        guard let directory else { throw StoreError.containerUnavailable }
        let id = UUID()
        try write(QueuedCommand(id: id, createdAt: date, command: command), to: Self.commandURL(id, in: directory))
        SharedSignal.commandPosted.post()
        return id
    }

    /// Sends a command and waits until the app has carried it out. Returns the resulting snapshot, or `nil`
    /// if the app did not answer in time. The command is withdrawn then, so it cannot surprise the user later.
    func deliver(
        _ command: SharedCommand, timeout: Duration = .seconds(5), pollInterval: Duration = .milliseconds(50)
    ) async throws -> SharedSnapshot? {
        guard let directory else { throw StoreError.containerUnavailable }
        let id = try send(command)
        // Also when the task is cancelled.
        defer { try? FileManager.default.removeItem(at: Self.commandURL(id, in: directory)) }
        let deadline = ContinuousClock.now + timeout
        while true {
            let snapshot = loadSnapshot()
            if snapshot.handledCommands.contains(id) { return snapshot }
            guard ContinuousClock.now < deadline else { return nil }
            try await Task.sleep(for: pollInterval)
        }
    }

    /// Returns waiting commands oldest first and removes them. Malformed and expired files are removed too.
    func drainCommands(now: Date = Date()) -> [ReceivedCommand] {
        guard let directory else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: Self.commandsURL(in: directory), includingPropertiesForKeys: nil
        )) ?? []

        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> QueuedCommand? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                // A file that cannot be removed would run again on every drain, so skip it.
                guard (try? FileManager.default.removeItem(at: url)) != nil else { return nil }
                return try? JSONDecoder().decode(QueuedCommand.self, from: data)
            }
            // A date in the future means the clock was changed; its real age is unknown.
            .filter { abs(now.timeIntervalSince($0.createdAt)) <= Self.commandLifetime }
            .sorted { $0.createdAt < $1.createdAt }
            .map { ReceivedCommand(id: $0.id, command: $0.command) }
    }

    private struct QueuedCommand: Codable {
        var id: UUID
        var createdAt: Date
        var command: SharedCommand
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    private static func snapshotURL(in directory: URL) -> URL { directory.appendingPathComponent("snapshot.json") }
    private static func commandsURL(in directory: URL) -> URL { directory.appendingPathComponent("Commands") }
    private static func commandURL(_ id: UUID, in directory: URL) -> URL {
        commandsURL(in: directory).appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: App Group

    static let appGroupDirectory: URL? = {
        let identifier = Bundle.main.object(forInfoDictionaryKey: "TuneBarAppGroup") as? String
        guard let identifier, isUsableGroupIdentifier(identifier) else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }()

    /// Without a signing team the prefix is empty, and macOS would ask the user about another app's data.
    static func isUsableGroupIdentifier(_ identifier: String?) -> Bool {
        guard let identifier else { return false }
        return !identifier.isEmpty && !identifier.hasPrefix(".")
    }
}

extension SharedSignal {
    /// Tells the other process to read the store. Darwin notifications cross the sandbox.
    func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(rawValue as CFString), nil, nil, true
        )
    }
}

/// Calls `handler` on the main run loop each time the signal is posted, until cancelled or released.
///
/// The notification center gets a number instead of a pointer to this object. A notification that is
/// already on its way when the observer goes away finds no handler, rather than freed memory.
final class SharedSignalObserver: Sendable {
    private let token: UInt
    private let signal: SharedSignal

    init(_ signal: SharedSignal, handler: @escaping @Sendable () -> Void) {
        self.signal = signal
        token = Handlers.shared.add(handler)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            UnsafeRawPointer(bitPattern: token),
            { _, observer, _, _, _ in Handlers.shared.handler(for: UInt(bitPattern: observer))?() },
            signal.rawValue as CFString,
            nil,
            .deliverImmediately
        )
    }

    deinit { cancel() }

    var isActive: Bool { Handlers.shared.handler(for: token) != nil }

    /// Safe to call more than once and from any thread.
    func cancel() {
        guard Handlers.shared.remove(token) else { return }
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            UnsafeRawPointer(bitPattern: token),
            CFNotificationName(signal.rawValue as CFString),
            nil
        )
    }

    /// `@unchecked` because the lock guards all mutable state.
    private final class Handlers: @unchecked Sendable {
        static let shared = Handlers()

        private let lock = NSLock()
        private var handlers: [UInt: @Sendable () -> Void] = [:]
        private var lastToken: UInt = 0

        func add(_ handler: @escaping @Sendable () -> Void) -> UInt {
            lock.withLock {
                // Starts at 1: zero would be a null observer.
                lastToken += 1
                handlers[lastToken] = handler
                return lastToken
            }
        }

        func handler(for token: UInt) -> (@Sendable () -> Void)? { lock.withLock { handlers[token] } }
        func remove(_ token: UInt) -> Bool { lock.withLock { handlers.removeValue(forKey: token) } != nil }
    }
}
