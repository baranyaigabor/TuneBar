import AppIntents
import SwiftUI
import WidgetKit

@main
struct TuneBarControlBundle: WidgetBundle {
    var body: some Widget { MicMuteControl() }
}

struct MicMuteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: SharedControlKind.micMute) {
            ControlWidgetToggle("Mute Microphone", isOn: SharedGroupStore().loadSnapshot().isMicMuted, action: SetMicMutedIntent()) { isOn in
                Image(systemName: isOn ? "mic.slash.fill" : "mic.fill")
            }
        }
    }
}
