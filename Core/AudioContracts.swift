import Foundation

// The boundary between the audio engine and the rest of the app.
// Implementations are `@Observable`, so SwiftUI tracks reads made through these protocols.

@MainActor
protocol AudioDeviceControlling: AnyObject {
    /// Connected, user-visible devices. TuneBar's own aggregate devices are excluded.
    var devices: [AudioDevice] { get }
    var defaultOutputUID: String? { get }
    var defaultInputUID: String? { get }

    /// 0...1
    var outputVolume: Float { get }
    var isOutputMuted: Bool { get }
    var canSetOutputVolume: Bool { get }
    /// False for a device with neither a mute nor a volume control.
    var canMuteOutput: Bool { get }
    /// 0...1
    var inputGain: Float { get }
    var isInputMuted: Bool { get }
    var canSetInputGain: Bool { get }
    var canMuteInput: Bool { get }

    /// Enforced only when a device connects or disconnects, so a manual choice holds until then.
    var priorities: DevicePriorities { get set }
    var isAutoSwitchEnabled: Bool { get set }
    /// Takes precedence over input priorities.
    var micLock: MicLockConfiguration { get set }

    func start()
    func stop()
    func selectOutput(uid: String)
    func selectInput(uid: String)
    func setOutputVolume(_ volume: Float)
    func setOutputMuted(_ muted: Bool)
    func setInputGain(_ gain: Float)
    func setInputMuted(_ muted: Bool)
}

@MainActor
protocol ProcessAudioControlling: AnyObject {
    /// Apps known to Core Audio; `isPlaying` tells whether they are producing output now.
    var apps: [AudioApp] { get }
    var permission: CapturePermission { get }
    /// Bundle ID to a short user-readable reason, for apps whose settings could not be applied.
    var failures: [String: String] { get }

    func start()
    /// Destroys every tap, aggregate device and IO proc.
    func stop()
    /// Neutral settings remove the tap. Settings for an app that is not running apply once it is.
    /// If the target device is missing, audio goes to the default output until it returns.
    func apply(_ settings: AppAudioSettings, to bundleID: String)
    /// Reads the permission again. macOS does not say when the user changes it in System Settings.
    func refreshPermission()
    /// Tries again after a failure.
    func retry(_ bundleID: String)
}

@MainActor
protocol InputMetering: AnyObject {
    var level: InputLevel { get }
    var status: InputMeterStatus { get }
    /// Called while the popover is visible only, so the mic indicator is not always on.
    func start()
    func stop()
}
