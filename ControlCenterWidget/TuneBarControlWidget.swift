import AppIntents
import SwiftUI
import WidgetKit

@main
struct TuneBarControlBundle: WidgetBundle {
    var body: some Widget {
        MicMuteControl()
        MicLockControl()
    }
}

// MARK: Microphone

struct MicMuteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: SharedControlKind.micMute, provider: Provider()) { isMuted in
            ControlWidgetToggle("Mute Microphone", isOn: isMuted, action: SetMicMutedIntent()) { isOn in
                Label(isOn ? "Muted" : "Not Muted", systemImage: isOn ? "mic.slash.fill" : "mic.fill")
                    .controlWidgetActionHint(isOn ? "Unmute Microphone" : "Mute Microphone")
            }
        }
        .displayName("Mute Microphone")
        .description("Mute or unmute the microphone.")
    }

    struct Provider: ControlValueProvider {
        let previewValue = false
        func currentValue() async throws -> Bool { SharedGroupStore().loadSnapshot().isMicMuted }
    }
}

struct MicLockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: SharedControlKind.micLock, provider: Provider()) { isLocked in
            ControlWidgetToggle("Mic Lock", isOn: isLocked, action: SetMicLockIntent()) { isOn in
                Label(isOn ? "On" : "Off", systemImage: isOn ? "lock.fill" : "lock.open.fill")
                    .controlWidgetActionHint(isOn ? "Turn Off Mic Lock" : "Turn On Mic Lock")
            }
        }
        .displayName("Mic Lock")
        .description("Keep your chosen microphone when a Bluetooth device connects.")
    }

    struct Provider: ControlValueProvider {
        let previewValue = false
        func currentValue() async throws -> Bool { SharedGroupStore().loadSnapshot().isMicLockEnabled }
    }
}
