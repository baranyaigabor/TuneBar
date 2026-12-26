import AppIntents
import SwiftUI
import WidgetKit

@main
struct TuneBarControlBundle: WidgetBundle {
    var body: some Widget {
        MenuControl()
        MicMuteControl()
        MicLockControl()
        ProfileControl()
    }
}

// MARK: Menu

/// Opens the whole TuneBar menu, as a click on the menu bar icon does.
struct MenuControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: SharedControlKind.menu) {
            ControlWidgetButton(action: ShowMenuIntent()) {
                Label("TuneBar", systemImage: "slider.horizontal.3")
                    .controlWidgetActionHint("Open TuneBar")
            }
        }
        .displayName("TuneBar")
        .description("Open the TuneBar menu.")
    }
}

// MARK: Toggles

/// What a toggle shows. While TuneBar is closed nothing is muted or locked by it, so the toggle is off and says why.
struct ToggleState {
    var isOn = false
    var isAppRunning = true
    var isSupported = true

    func title(isOn: Bool, on: LocalizedStringResource, off: LocalizedStringResource) -> LocalizedStringResource {
        if isOn { return on }
        guard isAppRunning else { return "TuneBar Not Open" }
        return isSupported ? off : "Not Available"
    }
}

// MARK: Microphone

struct MicMuteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: SharedControlKind.micMute, provider: Provider()) { state in
            ControlWidgetToggle("Mute Microphone", isOn: state.isOn, action: SetMicMutedIntent()) { isOn in
                Label {
                    Text(state.title(isOn: isOn, on: "Muted", off: "Not Muted"))
                } icon: {
                    Image(systemName: isOn ? "mic.slash.fill" : "mic.fill")
                }
                .controlWidgetActionHint(isOn ? "Unmute Microphone" : "Mute Microphone")
            }
            .disabled(!state.isSupported)
        }
        .displayName("Mute Microphone")
        .description("Mute or unmute the microphone.")
    }

    struct Provider: ControlValueProvider {
        let previewValue = ToggleState()
        func currentValue() async throws -> ToggleState {
            let snapshot = CommandDelivery.currentSnapshot()
            return ToggleState(
                isOn: snapshot.isRunning && snapshot.isMicMuted, isAppRunning: snapshot.isRunning,
                isSupported: !snapshot.isRunning || snapshot.canMuteMic
            )
        }
    }
}

struct MicLockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: SharedControlKind.micLock, provider: Provider()) { state in
            ControlWidgetToggle("Mic Lock", isOn: state.isOn, action: SetMicLockIntent()) { isOn in
                Label {
                    Text(state.title(isOn: isOn, on: "On", off: "Off"))
                } icon: {
                    Image(systemName: isOn ? "lock.fill" : "lock.open.fill")
                }
                .controlWidgetActionHint(isOn ? "Turn Off Mic Lock" : "Turn On Mic Lock")
            }
        }
        .displayName("Mic Lock")
        .description("Keep your chosen microphone when a Bluetooth device connects.")
    }

    struct Provider: ControlValueProvider {
        let previewValue = ToggleState()
        func currentValue() async throws -> ToggleState {
            let snapshot = CommandDelivery.currentSnapshot()
            return ToggleState(isOn: snapshot.isRunning && snapshot.isMicLockEnabled, isAppRunning: snapshot.isRunning)
        }
    }
}

// MARK: Profiles

struct ProfileControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: SharedControlKind.profile, provider: Provider()) { state in
            ControlWidgetButton(action: SwitchProfileIntent(profile: state.profile)) {
                Label(state.title, systemImage: state.symbolName)
                    .controlWidgetActionHint("Switch Profile")
            } actionLabel: { isSwitching in
                if isSwitching {
                    Text("Switching…")
                } else if let status = state.status {
                    Text(status)
                }
            }
            .disabled(state.profile == nil)
        }
        .displayName("Switch Profile")
        .description("Switch to a TuneBar profile.")
        .promptsForUserConfiguration()
    }

    enum State {
        case notChosen
        /// Chosen earlier, but no longer in the snapshot.
        case deleted
        case ready(ProfileEntity, isActive: Bool)

        /// Looks the profile up again, because the configuration may hold an old name or symbol.
        init(chosen: ProfileEntity?, in snapshot: SharedSnapshot) {
            guard let chosen else { self = .notChosen; return }
            guard let profile = snapshot.profiles.first(where: { $0.id == chosen.id }) else { self = .deleted; return }
            self = .ready(ProfileEntity(profile), isActive: snapshot.isRunning && snapshot.activeProfileID == profile.id)
        }

        var profile: ProfileEntity? {
            if case .ready(let profile, _) = self { profile } else { nil }
        }

        var title: String {
            switch self {
            case .notChosen: String(localized: "Choose Profile")
            case .deleted: String(localized: "Profile Deleted")
            case .ready(let profile, _): profile.name
            }
        }

        var symbolName: String {
            switch self {
            case .notChosen: "slider.horizontal.3"
            case .deleted: "exclamationmark.triangle.fill"
            case .ready(let profile, _): profile.symbolName
            }
        }

        var status: LocalizedStringResource? {
            switch self {
            case .notChosen, .deleted: "Edit to choose"
            case .ready(_, let isActive): isActive ? "Active" : nil
            }
        }
    }

    struct Provider: AppIntentControlValueProvider {
        /// The gallery shows this before a profile is chosen, so it uses an example.
        func previewValue(configuration: SelectProfileIntent) -> State {
            let example = SharedProfile(id: UUID(), name: String(localized: "Work"), symbolName: "briefcase.fill")
            return .ready(configuration.profile ?? ProfileEntity(example), isActive: false)
        }

        func currentValue(configuration: SelectProfileIntent) async throws -> State {
            State(chosen: configuration.profile, in: CommandDelivery.currentSnapshot())
        }
    }
}
