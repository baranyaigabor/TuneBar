import AppKit

/// Owns the state, because a `MenuBarExtra` builds its content only when it is first opened
/// and audio has to work before that.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState.live()
    private(set) lazy var statusItemInput = StatusItemInput(state: state)
    private var soundModuleInput: SoundModuleInput?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if #available(macOS 26, *) {
            let menu = MenuPanelController(state: state)
            state.showMenu = { menu.show() }
            // Later than the launch itself, which has more urgent work.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { menu.prepare() }
            soundModuleInput = SoundModuleInput(state: state) { menu.show(from: $0) }
        }
        state.start()
        statusItemInput.start()
        soundModuleInput?.start()
    }

    /// Opening TuneBar again is the way back in while its menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !state.showsMenuBarIcon else { return true }
        if #available(macOS 26, *) {
            state.showMenu()
        } else {
            state.setShowsMenuBarIcon(true)
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        soundModuleInput?.stop()
        statusItemInput.stop()
        state.stop()
    }
}
