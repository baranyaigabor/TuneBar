import SwiftUI

struct MasterOutputCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardHeader(
                title: "Output",
                detail: state.isOutputMuted ? "Muted" : state.canSetOutputVolume ? LevelFormat.percent(state.outputVolume) : nil
            )
            DevicePickerMenu(
                label: "Output Device",
                devices: state.outputs,
                selection: state.outputUID
            ) { uid in
                if let uid { state.selectOutput(uid: uid) }
            }
            HStack(spacing: 8) {
                CapsuleSlider(
                    label: "Output Volume",
                    value: state.outputVolume,
                    symbolName: LevelFormat.speakerSymbol(volume: state.outputVolume, isMuted: state.isOutputMuted),
                    isDimmed: state.isOutputMuted
                ) { state.setOutputVolume($0) }
                .disabled(!state.canSetOutputVolume)
                // Ends a drag when the device changes; its volume must not carry over to the new one.
                .id(state.outputUID)
                MuteButton(
                    name: "Output",
                    symbolName: "speaker.slash.fill",
                    isMuted: state.isOutputMuted
                ) { state.setOutputMuted(!state.isOutputMuted) }
                .disabled(!state.canMuteOutput)
            }
            if state.outputUID != nil, !state.canSetOutputVolume {
                Text("Use the controls on this device to change its volume.")
                    .font(.metadata)
                    .foregroundStyle(.secondary)
            }
        }
        .card()
    }
}

struct CardHeader: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack {
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let detail {
                Text(detail)
                    .font(.metadata)
                    .foregroundStyle(.secondary)
                    // The slider already speaks this value.
                    .accessibilityHidden(true)
            }
        }
    }
}

/// White when muted, like an active Control Center button.
struct MuteButton: View {
    let name: String
    let symbolName: String
    let isMuted: Bool
    let action: () -> Void

    var body: some View {
        let title = isMuted ? "Unmute \(name)" : "Mute \(name)"
        Button(title, systemImage: symbolName, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(IconButtonStyle(isOn: isMuted))
            .help(title)
    }
}
