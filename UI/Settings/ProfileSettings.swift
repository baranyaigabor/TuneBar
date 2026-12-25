import SwiftUI

struct ProfileSettings: View {
    @Environment(AppState.self) private var state
    @State private var profileToDelete: AudioProfile?
    @FocusState private var focusedProfile: UUID?

    var body: some View {
        VStack(spacing: 0) {
            if state.profiles.isEmpty {
                ContentUnavailableView(
                    "No Profiles",
                    systemImage: "slider.horizontal.3",
                    description: Text("A profile saves your devices, Mic Lock and app volumes.")
                )
            } else {
                Form {
                    Section("Profiles") {
                        ForEach(state.profiles) { profile in
                            ProfileRow(profile: profile, focus: $focusedProfile) { profileToDelete = profile }
                        }
                    }
                }
                .formStyle(.grouped)
            }
            HStack {
                Spacer()
                Button("Save Current Setup as Profile", action: create)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .confirmationDialog(
            "Delete “\(profileToDelete?.name ?? "")”?",
            isPresented: Binding(get: { profileToDelete != nil }, set: { if !$0 { profileToDelete = nil } }),
            presenting: profileToDelete
        ) { profile in
            Button("Delete", role: .destructive) { state.deleteProfile(id: profile.id) }
        } message: { _ in
            Text("You can’t undo this.")
        }
    }

    private func create() {
        let existing = Set(state.profiles.map(\.id))
        state.createProfile(
            name: AudioProfile.unusedName(among: state.profiles.map(\.name)),
            symbolName: "slider.horizontal.3"
        )
        // Ready to type a real name.
        focusedProfile = state.profiles.first { !existing.contains($0.id) }?.id
    }
}

private struct ProfileRow: View {
    let profile: AudioProfile
    let focus: FocusState<UUID?>.Binding
    let onDelete: () -> Void

    @Environment(AppState.self) private var state
    @State private var name = ""

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                Picker("Symbol", selection: Binding(
                    get: { profile.symbolName },
                    set: { state.renameProfile(id: profile.id, name: profile.name, symbolName: $0) }
                )) {
                    ForEach(symbols, id: \.self) { symbol in
                        Label(AudioProfile.symbolTitle(symbol), systemImage: symbol).tag(symbol)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Image(systemName: profile.symbolName)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(IconButtonStyle())
            .fixedSize()
            .accessibilityLabel("Symbol for \(profile.name)")
            .accessibilityValue(AudioProfile.symbolTitle(profile.symbolName))

            TextField("Name", text: $name)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.itemName)
                .focused(focus, equals: profile.id)
                .onSubmit(rename)
                .onChange(of: focus.wrappedValue) { old, new in
                    if old == profile.id, new != profile.id { rename() }
                }
                .onChange(of: profile.name, initial: true) { name = profile.name }

            Button("Update") { state.captureProfile(id: profile.id) }
                .help("Replace this profile with the current setup")
                .accessibilityLabel("Update \(profile.name) with the current setup")
            Button("Delete", systemImage: "trash", action: onDelete)
                .labelStyle(.iconOnly)
                .buttonStyle(IconButtonStyle())
                .help("Delete")
                .accessibilityLabel("Delete \(profile.name)")
        }
    }

    /// Keeps a symbol that came from elsewhere selectable.
    private var symbols: [String] {
        AudioProfile.symbolChoices.contains(profile.symbolName)
            ? AudioProfile.symbolChoices
            : [profile.symbolName] + AudioProfile.symbolChoices
    }

    private func rename() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            name = profile.name
            return
        }
        if trimmed != profile.name {
            state.renameProfile(id: profile.id, name: trimmed, symbolName: profile.symbolName)
        }
    }
}
