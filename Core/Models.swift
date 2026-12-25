import Foundation

enum AudioTransport: String, Codable, Sendable {
    case builtIn, usb, bluetooth, hdmi, displayPort, airPlay, thunderbolt, virtual, aggregate, other

    /// A kind this version does not know is still a usable device.
    init(from decoder: any Decoder) throws {
        self = AudioTransport(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }
}

struct AudioDevice: Identifiable, Hashable, Codable, Sendable {
    /// Core Audio device UID. Stable across reconnects, unlike `AudioObjectID`.
    let uid: String
    var name: String
    var transport: AudioTransport
    var hasOutput: Bool
    var hasInput: Bool

    var id: String { uid }
}

struct AudioApp: Identifiable, Hashable, Codable, Sendable {
    /// Bundle ID of the user-facing app. Helper processes are folded into their parent.
    let bundleID: String
    var name: String
    var isPlaying: Bool

    var id: String { bundleID }
}

/// Everything TuneBar remembers and applies for one app.
struct AppAudioSettings: Codable, Hashable, Sendable {
    static let volumeRange: ClosedRange<Float> = 0...2
    static let balanceRange: ClosedRange<Float> = -1...1
    static let neutral = AppAudioSettings()

    /// Linear gain. 1 is unchanged; values above 1 are boost.
    var volume: Float = 1
    var isMuted = false
    /// -1 is fully left, 0 is centred, 1 is fully right.
    var balance: Float = 0
    var isMono = false
    /// `nil` follows the default output. The UID is kept while the device is disconnected.
    var outputDeviceUID: String?

    /// A neutral app needs no tap and must be left untouched.
    var isNeutral: Bool { self == .neutral }

    var clamped: AppAudioSettings {
        var copy = self
        copy.volume = volume.isFinite ? min(max(volume, 0), 2) : 1
        copy.balance = balance.isFinite ? min(max(balance, -1), 1) : 0
        return copy
    }
}

extension AppAudioSettings {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            volume: values.value(.volume, or: 1), isMuted: values.value(.isMuted, or: false),
            balance: values.value(.balance, or: 0), isMono: values.value(.isMono, or: false),
            outputDeviceUID: values.value(.outputDeviceUID)
        )
    }
}

struct InputLevel: Equatable, Sendable {
    static let silent = InputLevel(peak: 0, rms: 0)
    /// Linear, 0...1.
    var peak: Float
    var rms: Float
}

enum InputMeterStatus: Sendable {
    case off, measuring
    /// The user has not allowed microphone access.
    case denied
    /// A Bluetooth microphone nobody uses. Opening it for the meter would lower the sound quality.
    case waiting
}

/// Device UIDs, highest priority first. May contain disconnected devices.
struct DevicePriorities: Codable, Equatable, Sendable {
    var outputs: [String] = []
    var inputs: [String] = []
}

extension DevicePriorities {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(outputs: values.elements(.outputs), inputs: values.elements(.inputs))
    }
}

struct MicLockConfiguration: Codable, Equatable, Sendable {
    var isEnabled = false
    /// The input to hold. `nil` means the built-in microphone, or another wired one if there is none.
    var inputUID: String?
}

extension MicLockConfiguration {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(isEnabled: values.value(.isEnabled, or: false), inputUID: values.value(.inputUID))
    }
}

struct AudioProfile: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// SF Symbol name.
    var symbolName: String
    var outputUID: String?
    var inputUID: String?
    /// `nil` leaves Mic Lock as it is.
    var micLock: MicLockConfiguration?
    /// Keyed by bundle ID.
    var apps: [String: AppAudioSettings] = [:]

    /// True until a setup was saved in it.
    var isEmpty: Bool { outputUID == nil && inputUID == nil && micLock == nil && apps.isEmpty }
}

extension AudioProfile {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(UUID.self, forKey: .id), name: try values.decode(String.self, forKey: .name),
            symbolName: values.value(.symbolName, or: "slider.horizontal.3"),
            outputUID: values.value(.outputUID), inputUID: values.value(.inputUID),
            micLock: values.value(.micLock), apps: values.elements(.apps)
        )
    }
}

enum CapturePermission: String, Sendable {
    case unknown, granted, denied
}

/// One row of the mixer.
struct MixerApp: Identifiable, Equatable, Sendable {
    var app: AudioApp
    var settings: AppAudioSettings
    var isPinned: Bool

    var id: String { app.bundleID }
}
