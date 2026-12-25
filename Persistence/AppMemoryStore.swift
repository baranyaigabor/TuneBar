import Foundation
import Observation

/// What TuneBar remembers about each app, keyed by bundle ID.
@MainActor @Observable
final class AppMemoryStore {
    struct Entry: Codable, Equatable {
        /// Shown while the app is not running.
        var name: String?
        var settings = AppAudioSettings.neutral
        var isPinned = false
        var isHidden = false

        fileprivate var isWorthKeeping: Bool { isPinned || isHidden || !settings.isNeutral }

        init() {}

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = values.value(.name)
            settings = values.value(.settings, or: .neutral)
            isPinned = values.value(.isPinned, or: false)
            isHidden = values.value(.isHidden, or: false)
        }
    }

    private(set) var entries: [String: Entry] = [:]
    @ObservationIgnored private let file: JSONFile<[String: Entry]>

    /// A `nil` directory keeps everything in memory.
    init(directory: URL?) {
        file = JSONFile(url: directory?.appending(path: "apps.json"))
        if case .loaded(let saved) = file.load() {
            entries = saved.mapValues { entry in
                var entry = entry
                entry.settings = entry.settings.clamped
                return entry
            }
        }
    }

    var pinned: Set<String> { Set(entries.filter(\.value.isPinned).keys) }
    var hidden: Set<String> { Set(entries.filter(\.value.isHidden).keys) }
    func settings(for bundleID: String) -> AppAudioSettings { entries[bundleID]?.settings ?? .neutral }
    func isPinned(_ bundleID: String) -> Bool { entries[bundleID]?.isPinned ?? false }
    func isHidden(_ bundleID: String) -> Bool { entries[bundleID]?.isHidden ?? false }
    func name(for bundleID: String) -> String? { entries[bundleID]?.name }

    func setSettings(_ settings: AppAudioSettings, for bundleID: String) {
        update(bundleID) { $0.settings = settings.clamped }
    }

    func setPinned(_ isPinned: Bool, bundleID: String) { update(bundleID) { $0.isPinned = isPinned } }
    func setHidden(_ isHidden: Bool, bundleID: String) { update(bundleID) { $0.isHidden = isHidden } }
    /// Has no effect on an app with nothing else to remember.
    func setName(_ name: String, for bundleID: String) { update(bundleID) { $0.name = name } }

    func flush() { file.flush() }

    private func update(_ bundleID: String, _ change: (inout Entry) -> Void) {
        var entry = entries[bundleID] ?? Entry()
        change(&entry)
        let updated = entry.isWorthKeeping ? entry : nil
        guard updated != entries[bundleID] else { return }
        entries[bundleID] = updated
        file.scheduleSave(entries)
    }
}
