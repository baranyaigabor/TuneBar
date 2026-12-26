import Foundation
import Observation

/// Device rules and options that apply to the whole app.
struct StoredSettings: Codable, Equatable, Sendable {
    var priorities = DevicePriorities()
    var isAutoSwitchEnabled = false
    var micLock = MicLockConfiguration()
    /// Every device seen so far, so disconnected ones keep their names in the priority lists.
    var knownDevices: [AudioDevice] = []
    var showsMenuBarIcon = true
    var opensFromSoundModule = false
}

extension StoredSettings {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            priorities: values.value(.priorities, or: DevicePriorities()),
            isAutoSwitchEnabled: values.value(.isAutoSwitchEnabled, or: false),
            micLock: values.value(.micLock, or: MicLockConfiguration()),
            knownDevices: values.elements(.knownDevices),
            showsMenuBarIcon: values.value(.showsMenuBarIcon, or: true),
            opensFromSoundModule: values.value(.opensFromSoundModule, or: false)
        )
    }
}

@MainActor @Observable
final class SettingsStore {
    /// True until something was saved; the engine's own defaults apply then.
    let isFirstLaunch: Bool

    var value: StoredSettings {
        didSet {
            if value != oldValue { file.scheduleSave(value) }
        }
    }

    @ObservationIgnored private let file: JSONFile<StoredSettings>

    /// A `nil` directory keeps everything in memory.
    init(directory: URL?) {
        file = JSONFile(url: directory?.appending(path: "settings.json"))
        let result = file.load()
        isFirstLaunch = result == .missing
        value = if case .loaded(let saved) = result { saved } else { StoredSettings() }
    }

    func flush() { file.flush() }
}
