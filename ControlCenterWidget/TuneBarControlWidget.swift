import AppIntents
import SwiftUI
import WidgetKit

@main
struct TuneBarControlBundle: WidgetBundle {
    var body: some Widget {
        MicMuteControl()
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
