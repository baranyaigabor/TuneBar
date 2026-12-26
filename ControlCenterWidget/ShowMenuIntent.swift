import AppIntents

/// Opens the TuneBar menu. Compiled into the app too, because an intent that brings the app
/// forward has to exist there, and the system may then run it in either process.
///
/// It sends a command instead of opening the window itself, so both processes work the same way.
/// A command sent before the app has started waits in the store and runs at launch.
@available(macOS 26, *)
struct ShowMenuIntent: AppIntent {
    static let title: LocalizedStringResource = "Open TuneBar"
    static let isDiscoverable = false
    /// Bringing the app forward also closes Control Center, which would cover the menu.
    static let supportedModes: IntentModes = .foreground(.immediate)

    func perform() async throws -> some IntentResult {
        _ = try await SharedGroupStore().deliver(.showMenu)
        return .result()
    }
}
