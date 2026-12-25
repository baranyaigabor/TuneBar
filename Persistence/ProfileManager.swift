import Foundation
import Observation

/// The saved profiles and which one is active.
@MainActor @Observable
final class ProfileManager {
    private struct Contents: Codable, Equatable {
        var profiles: [AudioProfile] = []
        var activeProfileID: UUID?

        init() {}

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            // Unlike a damaged entry, a missing list means this is not a profile file.
            _ = try values.decode([Ignored].self, forKey: .profiles)
            profiles = values.elements(.profiles)
            activeProfileID = values.value(.activeProfileID)
        }

        private struct Ignored: Decodable { init(from decoder: any Decoder) {} }
    }

    private var contents = Contents()
    @ObservationIgnored private let file: JSONFile<Contents>

    /// A `nil` directory keeps everything in memory.
    init(directory: URL?) {
        file = JSONFile(url: directory?.appending(path: "profiles.json"))
        switch file.load() {
        case .loaded(let saved):
            contents = saved
            if profile(id: saved.activeProfileID) == nil { contents.activeProfileID = nil }
        case .missing:
            contents.profiles = Self.defaults
            saveNow()
        case .setAside:
            // The user may have deleted the defaults. Saving keeps the next launch from looking like the first.
            saveNow()
        }
    }

    /// They store nothing yet. Choosing one for the first time saves the current setup in it.
    private static var defaults: [AudioProfile] {
        [
            AudioProfile(name: "Work", symbolName: "briefcase.fill"),
            AudioProfile(name: "Gaming", symbolName: "gamecontroller.fill"),
            AudioProfile(name: "Music", symbolName: "music.note")
        ]
    }

    var profiles: [AudioProfile] { contents.profiles }

    var activeProfileID: UUID? {
        get { contents.activeProfileID }
        set { update { $0.activeProfileID = newValue } }
    }

    var activeProfile: AudioProfile? { profile(id: activeProfileID) }

    func profile(id: UUID?) -> AudioProfile? { contents.profiles.first { $0.id == id } }

    func add(_ profile: AudioProfile) { update { $0.profiles.append(profile) } }

    /// Replaces the profile with the same ID. Does nothing if it was deleted.
    func replace(_ profile: AudioProfile) {
        update { contents in
            guard let index = contents.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
            contents.profiles[index] = profile
        }
    }

    func delete(id: UUID) {
        update { contents in
            contents.profiles.removeAll { $0.id == id }
            if contents.activeProfileID == id { contents.activeProfileID = nil }
        }
    }

    func flush() { file.flush() }

    private func update(_ change: (inout Contents) -> Void) {
        var updated = contents
        change(&updated)
        guard updated != contents else { return }
        contents = updated
        file.scheduleSave(updated)
    }

    private func saveNow() {
        file.scheduleSave(contents)
        file.flush()
    }
}
