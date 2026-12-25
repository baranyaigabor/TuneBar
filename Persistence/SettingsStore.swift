import Foundation
import Observation

/// Device rules that apply to the whole app.
struct StoredSettings: Codable, Equatable, Sendable {
    var priorities = DevicePriorities()
    var isAutoSwitchEnabled = true
    var micLock = MicLockConfiguration()
    /// Every device seen so far, so disconnected ones keep their names in the priority lists.
    var knownDevices: [AudioDevice] = []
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
        if case .loaded(let saved) = file.load() {
            value = saved
            isFirstLaunch = false
        } else {
            value = StoredSettings()
            isFirstLaunch = true
        }
    }

    func flush() { file.flush() }
}
