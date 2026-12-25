import SwiftUI

struct AppMixerListView: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedAppID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardHeader(title: "Apps")
            if state.capturePermission == .denied {
                PermissionNotice()
            } else if state.mixerApps.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .card()
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(state.mixerApps) { app in
                    AppMixerRow(app: app, isExpanded: expandedAppID == app.id) {
                        withAnimation(reduceMotion ? nil : .tuneBar) {
                            expandedAppID = expandedAppID == app.id ? nil : app.id
                        }
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        // Shows that there is more when the list happens to end between two rows.
        .scrollIndicatorsFlash(onAppear: true)
        .scrollIndicatorsFlash(trigger: state.mixerApps.count)
        // Lets knob shadows and the scroller use the card's padding.
        .contentMargins(.horizontal, Metrics.cardPadding, for: .scrollContent)
        .padding(.horizontal, -Metrics.cardPadding)
    }

    private var emptyState: some View {
        VStack(spacing: 2) {
            Text("No Apps Playing").font(.itemName)
            Text("Apps appear here when they play sound.")
                .font(.metadata)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

private struct PermissionNotice: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("TuneBar can’t adjust app volume").font(.itemName)
            Text("Allow TuneBar under System Audio Recording Only. Audio is adjusted on this Mac and never recorded.")
                .font(.metadata)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open System Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AudioCapture") {
                    openURL(url)
                }
            }
            .controlSize(.small)
        }
    }
}

private struct AppMixerRow: View {
    let app: MixerApp
    let isExpanded: Bool
    let onToggleExpanded: () -> Void

    @Environment(AppState.self) private var state

    private var settings: AppAudioSettings { app.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                iconButton
                VStack(alignment: .leading, spacing: 2) {
                    titleRow
                    CapsuleSlider(
                        label: "\(app.app.name) Volume",
                        value: settings.volume,
                        scale: .boost,
                        symbolName: LevelFormat.speakerSymbol(volume: settings.volume, isMuted: settings.isMuted),
                        height: Metrics.appSlider,
                        isDimmed: settings.isMuted
                    ) { volume in update { $0.volume = volume } }
                    if let note {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            noteRow(note)
                            if state.failure(for: app.id) != nil {
                                Button("Try Again") { state.retryApp(app.id) }.controlSize(.small)
                            }
                        }
                    }
                }
            }
            if isExpanded {
                AppDetailPanel(app: app, update: update)
                    .padding(.leading, 42)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button(app.isPinned ? "Unpin" : "Pin", systemImage: app.isPinned ? "pin.slash" : "pin") {
                state.setPinned(!app.isPinned, bundleID: app.id)
            }
            Button("Hide", systemImage: "eye.slash") { state.setHidden(true, bundleID: app.id) }
        }
        .accessibilityAction(named: app.isPinned ? "Unpin" : "Pin") { state.setPinned(!app.isPinned, bundleID: app.id) }
        .accessibilityAction(named: "Hide") { state.setHidden(true, bundleID: app.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(app.app.name)
    }

    private var iconButton: some View {
        let title = settings.isMuted ? "Unmute \(app.app.name)" : "Mute \(app.app.name)"
        return Button { update { $0.isMuted.toggle() } } label: {
            AppIcon(bundleID: app.id, size: 32)
                .opacity(settings.isMuted ? 0.25 : 1)
                .overlay {
                    if settings.isMuted {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
        .help(title)
        .accessibilityLabel(title)
    }

    private var titleRow: some View {
        HStack(spacing: 6) {
            Text(app.app.name)
                .font(.itemName)
                .foregroundStyle(app.app.isPlaying ? .primary : .secondary)
                .lineLimit(1)
                .accessibilityHidden(true)
            if app.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Pinned")
            }
            Spacer(minLength: 4)
            Text(settings.isMuted ? "Muted" : LevelFormat.percent(settings.volume))
                .font(.metadata)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            DevicePickerMenu(
                label: "\(app.app.name) Output",
                devices: state.outputs,
                selection: settings.outputDeviceUID,
                disconnected: missingOutput,
                defaultTitle: "Default Output",
                style: .compact
            ) { uid in update { $0.outputDeviceUID = uid } }
            Button(action: onToggleExpanded) {
                Image(systemName: "chevron.right").rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            .buttonStyle(IconButtonStyle())
            .help("Balance and Mono")
            .accessibilityLabel("Balance and Mono for \(app.app.name)")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        }
    }

    private func noteRow(_ note: (symbol: String, text: String)) -> some View {
        Label {
            Text(note.text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: note.symbol)
        }
        .labelStyle(NoteLabelStyle())
    }

    /// A failure matters more than a missing device, which already falls back to the default output.
    private var note: (symbol: String, text: String)? {
        if let failure = state.failure(for: app.id) { return ("exclamationmark.triangle.fill", failure) }
        guard let uid = settings.outputDeviceUID, !state.outputs.contains(where: { $0.uid == uid }) else { return nil }
        return ("arrow.uturn.backward", "\(missingOutput?.name ?? "Saved device") is not connected. Using default output.")
    }

    private var missingOutput: AudioDevice? {
        state.knownDevices.first { $0.uid == settings.outputDeviceUID }
    }

    private func update(_ change: (inout AppAudioSettings) -> Void) {
        state.updateApp(app.id, change)
    }
}

private struct NoteLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
        .font(.metadata)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

private struct AppDetailPanel: View {
    let app: MixerApp
    let update: ((inout AppAudioSettings) -> Void) -> Void

    @Environment(AppState.self) private var state

    private var settings: AppAudioSettings { app.settings }
    private var appName: String { app.app.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Balance")
                Spacer()
                Text(LevelFormat.balance(settings.balance)).foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            HStack(spacing: 8) {
                Text("L").foregroundStyle(.secondary).accessibilityHidden(true)
                CapsuleSlider(
                    label: "\(appName) Balance",
                    value: settings.balance,
                    scale: .balance,
                    height: Metrics.appSlider,
                    valueText: LevelFormat.balance
                ) { balance in update { $0.balance = balance } }
                Text("R").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            HStack {
                Text("Mono").accessibilityHidden(true)
                Spacer()
                Toggle("\(appName) Mono", isOn: Binding(
                    get: { settings.isMono },
                    set: { isMono in update { $0.isMono = isMono } }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
            }
            HStack(spacing: 8) {
                Button(app.isPinned ? "Unpin" : "Pin", systemImage: app.isPinned ? "pin.slash" : "pin") {
                    state.setPinned(!app.isPinned, bundleID: app.id)
                }
                .help("Pinned apps stay in the mixer when they are silent")
                Button("Hide", systemImage: "eye.slash") { state.setHidden(true, bundleID: app.id) }
                    .help("Show it again in Settings > Apps")
            }
            .controlSize(.small)
        }
        .font(.metadata)
    }
}
