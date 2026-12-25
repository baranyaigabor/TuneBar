import SwiftUI

struct MicrophoneCard: View {
    @Environment(AppState.self) private var state
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardHeader(
                title: "Microphone",
                detail: state.isInputMuted ? "Muted" : state.canSetInputGain ? LevelFormat.percent(state.inputGain) : nil
            )
            DevicePickerMenu(
                label: "Input Device",
                devices: state.inputs,
                selection: state.inputUID,
                isInput: true
            ) { uid in
                if let uid { state.selectInput(uid: uid) }
            }
            HStack(spacing: 8) {
                CapsuleSlider(
                    label: "Microphone Level",
                    value: state.inputGain,
                    symbolName: state.isInputMuted ? "mic.slash.fill" : "mic.fill",
                    isDimmed: state.isInputMuted
                ) { state.setInputGain($0) }
                .disabled(!state.canSetInputGain)
                // Ends a drag when the device changes; its level must not carry over to the new one.
                .id(state.inputUID)
                MuteButton(
                    name: "Microphone",
                    symbolName: "mic.slash.fill",
                    isMuted: state.isInputMuted
                ) { state.setInputMuted(!state.isInputMuted) }
                .disabled(!state.canMuteInput)
            }
            InputLevelMeter()
            meterNote
            if state.inputUID != nil, !state.canSetInputGain {
                Text(state.canMuteInput ? "This microphone sets its own level." : "This microphone can’t be adjusted or muted here.")
                    .font(.metadata)
                    .foregroundStyle(.secondary)
            }
            micLockToggle
        }
        .card()
    }

    /// Says why the meter stays flat.
    @ViewBuilder private var meterNote: some View {
        switch state.inputMeterStatus {
        case .denied:
            HStack(alignment: .firstTextBaseline) {
                Text("Microphone access is off.").foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Open Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone") {
                        openURL(url)
                    }
                }
                .controlSize(.small)
            }
            .font(.metadata)
        case .waiting:
            Text("Level appears when an app uses this mic.")
                .font(.metadata)
                .foregroundStyle(.secondary)
        case .off, .measuring:
            EmptyView()
        }
    }

    private var micLockToggle: some View {
        HStack(spacing: 8) {
            Group {
                Image(systemName: state.micLock.isEnabled ? "lock.fill" : "lock.open.fill")
                    .font(.system(size: 12))
                    .frame(width: 20)
                Text("Mic Lock").font(.itemName)
                Spacer(minLength: 4)
                Text(lockedInputName)
                    .font(.metadata)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityHidden(true)
            Toggle("Mic Lock, \(lockedInputName)", isOn: Binding(
                get: { state.micLock.isEnabled },
                set: { isEnabled in
                    var configuration = state.micLock
                    configuration.isEnabled = isEnabled
                    state.setMicLock(configuration)
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
        }
        .frame(height: Metrics.iconButton)
        .help("Keeps your microphone selected when Bluetooth headphones connect, so they stay in high quality.")
    }

    private var lockedInputName: String {
        guard let uid = state.micLock.inputUID else { return "Built-in" }
        return state.inputs.first { $0.uid == uid }?.name ?? "Not connected"
    }
}

/// Reads the level itself, so its frequent updates redraw only this view.
private struct InputLevelMeter: View {
    @Environment(AppState.self) private var state
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let level = state.isInputMuted ? .silent : state.inputLevel
        let rms = CGFloat(LevelFormat.meterFraction(level.rms))
        let peak = CGFloat(LevelFormat.meterFraction(level.peak))
        Canvas { context, size in
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            context.fill(track, with: .color(.primary.opacity(contrast == .increased ? 0.25 : 0.12)))
            context.clip(to: track)
            context.fill(Path(CGRect(x: 0, y: 0, width: size.width * rms, height: size.height)), with: .color(.primary.opacity(0.6)))
            if peak > 0 {
                context.fill(Path(CGRect(x: size.width * peak - 2, y: 0, width: 2, height: size.height)), with: .color(.primary))
            }
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel("Input Level")
        .accessibilityValue(LevelFormat.percent(Float(rms)))
        .accessibilityAddTraits(.updatesFrequently)
    }
}
