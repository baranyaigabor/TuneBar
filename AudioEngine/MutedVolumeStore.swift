import Foundation

/// Remembers the volume of devices TuneBar mutes by turning them down to zero.
/// Kept on disk, so a crash cannot leave a microphone at zero with nothing knowing its real gain.
@MainActor
struct MutedVolumeStore {
    typealias Volumes = [AudioDirection: [String: Float]]

    var load: () -> Volumes
    var save: (Volumes) -> Void

    static func inMemory() -> MutedVolumeStore {
        var volumes: Volumes = [:]
        return MutedVolumeStore(load: { volumes }, save: { volumes = $0 })
    }

    static func userDefaults(_ defaults: UserDefaults = .standard, key: String = "VolumesBeforeMute") -> MutedVolumeStore {
        MutedVolumeStore(
            load: {
                let saved = defaults.dictionary(forKey: key) as? [String: [String: Float]] ?? [:]
                return saved.reduce(into: [:]) { volumes, entry in
                    if let direction = AudioDirection(rawValue: entry.key) { volumes[direction] = entry.value }
                }
            },
            save: { volumes in
                let saved = volumes.filter { !$0.value.isEmpty }
                defaults.set(Dictionary(uniqueKeysWithValues: saved.map { ($0.key.rawValue, $0.value) }), forKey: key)
            }
        )
    }
}
