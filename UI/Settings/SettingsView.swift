import SwiftUI

struct SettingsView: View {
    enum Pane: String, CaseIterable {
        case general, devices, apps, profiles, shortcuts, about
    }

    @State private var pane: Pane

    init(pane: Pane = .general) {
        _pane = State(initialValue: pane)
    }

    var body: some View {
        TabView(selection: $pane) {
            Tab("General", systemImage: "gearshape", value: .general) { GeneralSettings() }
            Tab("Devices", systemImage: "hifispeaker.2", value: .devices) { DeviceSettings() }
            Tab("Apps", systemImage: "square.grid.2x2", value: .apps) { AppSettings() }
            Tab("Profiles", systemImage: "slider.horizontal.3", value: .profiles) { ProfileSettings() }
            Tab("Shortcuts", systemImage: "keyboard", value: .shortcuts) { ShortcutSettings() }
            Tab("About", systemImage: "info.circle", value: .about) { AboutSettings() }
        }
        .frame(width: 560, height: 440)
    }
}

private struct GeneralSettings: View {
    @Environment(AppState.self) private var state
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                Toggle("Open TuneBar at login", isOn: Binding(
                    get: { state.launchesAtLogin },
                    set: { state.setLaunchesAtLogin($0) }
                ))
            } footer: {
                if let error = state.launchAtLoginError {
                    Text("Couldn’t change this setting. \(error)").foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle("Show TuneBar in the menu bar", isOn: Binding(
                    get: { state.showsMenuBarIcon },
                    set: { state.setShowsMenuBarIcon($0) }
                ))
            } footer: {
                Text(iconNote).foregroundStyle(.secondary)
            }
            if #available(macOS 26, *) { soundModule }
        }
        .formStyle(.grouped)
        // The user can also change this in System Settings.
        .onAppear { state.refreshLaunchesAtLogin() }
    }

    private var soundModule: some View {
        Section {
            Toggle("Open TuneBar from Sound in Control Center", isOn: Binding(
                get: { state.opensFromSoundModule },
                set: { state.setOpensFromSoundModule($0) }
            ))
            if state.soundModuleNeedsPermission {
                LabeledContent("Allow TuneBar under Accessibility") {
                    Button("Open System Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
                            openURL(url)
                        }
                    }
                }
            }
        } header: {
            Text("Experimental")
        } footer: {
            Text("TuneBar opens instead of the macOS Sound panel. The slider and AirPlay stay the same. To do this, TuneBar checks where you click. A macOS update can stop this from working.")
                .foregroundStyle(.secondary)
        }
    }

    private var iconNote: LocalizedStringKey {
        if #available(macOS 26, *) {
            "Without the icon, open TuneBar from Control Center or open the app again."
        } else {
            "To bring the icon back, open TuneBar again."
        }
    }
}

private struct ShortcutSettings: View {
    var body: some View {
        Form {
            Section("Menu Bar Icon") {
                LabeledContent("Change the output volume", value: "Scroll")
                LabeledContent("Mute or unmute the microphone", value: "Option-click")
            }
            Section("Sliders") {
                LabeledContent("Adjust", value: "Drag or scroll")
                LabeledContent("Adjust in steps", value: "Arrow keys")
                LabeledContent("Go to the lowest or highest value", value: "Home or End")
            }
            Section("Apps") {
                LabeledContent("Mute or unmute an app", value: "Click its icon")
                LabeledContent("Pin or hide an app", value: "Control-click or expand its row")
            }
            Section {
                LabeledContent("Open Settings", value: "⌘,")
                LabeledContent("Quit TuneBar", value: "⌘Q")
            } header: {
                Text("Popover")
            } footer: {
                Text("To move between sliders with Tab, turn on Keyboard navigation in System Settings > Keyboard.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AboutSettings: View {
    var body: some View {
        VStack(spacing: 16) {
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(width: 200)
                .padding(.vertical, 36)
                .frame(maxWidth: .infinity)
                .background(.black, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("TuneBar").font(.system(size: 22, weight: .semibold))
                Text("Version \(version)").font(.metadata).foregroundStyle(.secondary)
            }
            Text("Volume, routing and microphone control for every app, from the menu bar.")
                .font(.system(size: 13))
                .multilineTextAlignment(.center)
            if let url = URL(string: "https://github.com/baranyaigabor/TuneBar") {
                Link("View on GitHub", destination: url)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "\(version) (\(build))"
    }
}

#Preview {
    SettingsView().environment(AppState.preview())
}
