import AppKit
import CoreAudio

struct AudioProcess: Equatable, Sendable {
    var objectID: AudioObjectID
    var identity: ProcessIdentity
    var isPlaying: Bool
}

enum ProcessHardwareEvent: Equatable {
    case changed
    /// Something the app's tap depends on stopped or changed underneath it.
    case tapBroken(String)
    /// The audio server restarted and every object ID is invalid.
    case restarted
}

/// The Core Audio facts `ProcessTapManager` decides on.
@MainActor
protocol ProcessHardware: AnyObject {
    /// Every process Core Audio knows, except TuneBar's own.
    func processes() -> [AudioProcess]
    func outputDeviceUIDs() -> Set<String>
    func defaultOutputUID() -> String?
    func startObserving(_ handler: @escaping (ProcessHardwareEvent) -> Void)
    /// Sends `tapBroken` when one of these changes. Replaces the app's earlier watches.
    func watch(_ watches: [AudioWatch], for bundleID: String)
    func stopObserving()
}

@MainActor
final class CoreAudioProcessHardware: ProcessHardware {
    private typealias ResponsibleLookup = @convention(c) (pid_t) -> pid_t

    /// Not in the headers. Without it, WebKit audio shows up as "com.apple.WebKit.GPU" and still works.
    private static let responsibleLookup = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid"
    ).map { unsafeBitCast($0, to: ResponsibleLookup.self) }

    private var identities: [AudioObjectID: ProcessIdentity?] = [:]
    private var handler: ((ProcessHardwareEvent) -> Void)?
    private var systemListeners: [PropertyListener] = []
    private var processListeners: [AudioObjectID: [PropertyListener]] = [:]
    private var tapListeners: [String: [PropertyListener]] = [:]

    func processes() -> [AudioProcess] {
        let objects = AudioObjectID.system.readArray(
            AudioProperty(kAudioHardwarePropertyProcessObjectList), of: AudioObjectID(0)
        )
        let current = Set(objects)
        identities = identities.filter { current.contains($0.key) }
        observeProcesses(current)
        return objects.compactMap { object in
            guard let identity = identity(of: object) else { return nil }
            let isPlaying = object.readFlag(AudioProperty(kAudioProcessPropertyIsRunningOutput)) ?? false
            return AudioProcess(objectID: object, identity: identity, isPlaying: isPlaying)
        }
    }

    func outputDeviceUIDs() -> Set<String> {
        Set(AudioObjectID.system.readArray(AudioProperty(kAudioHardwarePropertyDevices), of: AudioObjectID(0))
            .filter { $0.streamCount(kAudioObjectPropertyScopeOutput) > 0 }
            .compactMap { $0.readString(AudioProperty(kAudioDevicePropertyDeviceUID)) }
            .filter { !OwnedAggregate.owns(uid: $0) })
    }

    func defaultOutputUID() -> String? {
        AudioObjectID.system
            .read(AudioProperty(kAudioHardwarePropertyDefaultOutputDevice), initial: AudioObjectID(0))?
            .readString(AudioProperty(kAudioDevicePropertyDeviceUID))
    }

    func startObserving(_ handler: @escaping (ProcessHardwareEvent) -> Void) {
        stopObserving()
        self.handler = handler
        systemListeners = [
            kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice
        ].map { PropertyListener(.system, AudioProperty($0)) { handler(.changed) } }
        systemListeners.append(PropertyListener(.system, AudioProperty(kAudioHardwarePropertyServiceRestarted)) { [weak self] in
            // The new server does not know our listeners, and every object ID is new.
            self?.identities = [:]
            self?.startObserving(handler)
            handler(.restarted)
        })
    }

    func stopObserving() {
        handler = nil
        systemListeners.forEach { $0.cancel() }
        systemListeners = []
        observeProcesses([])
        for bundleID in tapListeners.keys { watch([], for: bundleID) }
    }

    func watch(_ watches: [AudioWatch], for bundleID: String) {
        tapListeners[bundleID]?.forEach { $0.cancel() }
        tapListeners[bundleID] = nil
        guard let handler, !watches.isEmpty else { return }
        tapListeners[bundleID] = watches.map { watch in
            PropertyListener(watch.object, watch.property) { handler(.tapBroken(bundleID)) }
        }
    }

    private func observeProcesses(_ current: Set<AudioObjectID>) {
        for (object, listeners) in processListeners where !current.contains(object) {
            listeners.forEach { $0.cancel() }
            processListeners[object] = nil
        }
        guard let handler else { return }
        for object in current where processListeners[object] == nil {
            // Both, because either one may change without a notification for the other.
            processListeners[object] = [kAudioProcessPropertyIsRunningOutput, kAudioProcessPropertyIsRunning].map {
                PropertyListener(object, AudioProperty($0)) { handler(.changed) }
            }
        }
    }

    // MARK: Identity

    private func identity(of object: AudioObjectID) -> ProcessIdentity? {
        if let known = identities[object] { return known }
        guard let pid = object.read(AudioProperty(kAudioProcessPropertyPID), initial: pid_t(0)) else { return nil }
        let identity = pid == getpid() ? nil : resolve(object, pid: pid)
        identities[object] = .some(identity)
        return identity
    }

    private func resolve(_ object: AudioObjectID, pid: pid_t) -> ProcessIdentity? {
        let process = facts(pid: pid, bundleID: object.readString(AudioProperty(kAudioProcessPropertyBundleID)))
        let owner = Self.responsibleLookup?(pid) ?? pid
        let responsible = owner > 0 && owner != pid ? facts(pid: owner, bundleID: nil) : nil
        let identity = ProcessFolding.identity(of: process, responsible: responsible, bundle: bundle)
        return identity?.bundleID == Bundle.main.bundleIdentifier ? nil : identity
    }

    private func facts(pid: pid_t, bundleID: String?) -> ProcessFacts {
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        let app = NSRunningApplication(processIdentifier: pid)
        return ProcessFacts(
            bundleID: bundleID ?? app?.bundleIdentifier,
            executablePath: String(decoding: path.prefix(Int(max(length, 0))), as: UTF8.self),
            isRegularApp: app?.activationPolicy == .regular
        )
    }

    private func bundle(at path: String) -> ProcessFolding.Bundle? {
        guard let bundleID = Bundle(path: path)?.bundleIdentifier else { return nil }
        let name = FileManager.default.displayName(atPath: path)
        return ProcessFolding.Bundle(
            bundleID: bundleID,
            name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name,
            isRunningAsRegularApp: NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .contains { $0.activationPolicy == .regular }
        )
    }
}
