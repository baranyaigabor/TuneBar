import SwiftUI

@main
struct TuneBarApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        // The user can also drag the icon out of the menu bar, which changes the setting.
        MenuBarExtra(isInserted: Binding(
            get: { delegate.state.showsMenuBarIcon },
            set: { delegate.state.setShowsMenuBarIcon($0) }
        )) {
            PopoverRoot(state: delegate.state, input: delegate.statusItemInput)
        } label: {
            MenuBarLabel(state: delegate.state)
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(replacing: .appSettings) {
                OpenSettingsButton().keyboardShortcut(",")
            }
        }

        Settings {
            SettingsView().environment(delegate.state)
        }
    }
}

private struct PopoverRoot: View {
    let state: AppState
    let input: StatusItemInput
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ControlCenterPopover()
            .environment(state)
            .background(WindowVisibilityReader { isVisible in
                if isVisible, input.isOptionClickOpeningPopover() {
                    dismiss()
                } else {
                    state.setPopoverVisible(isVisible)
                    // With keyboard navigation on, the system selects a control at once. Tab still does, on request.
                    if isVisible { DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) } }
                }
            })
    }
}

private struct MenuBarLabel: View {
    let state: AppState

    var body: some View {
        Image(nsImage: state.isInputMuted ? MenuBarIcon.microphoneMuted : MenuBarIcon.normal)
            .accessibilityLabel(state.isInputMuted ? "TuneBar, microphone muted" : "TuneBar")
    }
}
