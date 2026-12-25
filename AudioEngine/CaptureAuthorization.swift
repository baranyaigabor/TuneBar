import Foundation

@MainActor
protocol CaptureAuthorizing: AnyObject {
    var status: CapturePermission { get }
    /// Shows the system prompt if the user has not decided yet.
    func request(_ completion: @escaping @MainActor () -> Void)
}

/// The "System Audio Recording Only" permission.
///
/// macOS has no public way to ask for its state, and a tap created without it succeeds but delivers
/// silence, which would mute the app. So this uses the same TCC calls the system frameworks use.
/// If they ever disappear the status is `denied`: no tap is made, every app stays audible and the UI says so.
@MainActor
final class SystemCaptureAuthorization: CaptureAuthorizing {
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private let service = "kTCCServiceAudioCapture" as CFString
    private let preflight: Preflight?
    private let requestAccess: Request?

    init() {
        let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_LAZY)
        preflight = dlsym(library, "TCCAccessPreflight").map { unsafeBitCast($0, to: Preflight.self) }
        requestAccess = dlsym(library, "TCCAccessRequest").map { unsafeBitCast($0, to: Request.self) }
    }

    var status: CapturePermission {
        guard let preflight, requestAccess != nil else { return .denied }
        return switch preflight(service, nil) {
        case 0: .granted
        case 1: .denied
        default: .unknown
        }
    }

    func request(_ completion: @escaping @MainActor () -> Void) {
        requestAccess?(service, nil) { @Sendable _ in
            DispatchQueue.main.async { completion() }
        }
    }
}
