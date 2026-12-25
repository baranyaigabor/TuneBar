import AppKit

/// Owns the state, because a `MenuBarExtra` builds its content only when it is first opened
/// and audio has to work before that.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState.live()
    private(set) lazy var statusItemInput = StatusItemInput(state: state)

    func applicationDidFinishLaunching(_ notification: Notification) {
        state.start()
        statusItemInput.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusItemInput.stop()
        state.stop()
    }
}
