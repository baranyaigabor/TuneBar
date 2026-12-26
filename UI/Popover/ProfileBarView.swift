import SwiftUI

/// One-click profiles at the top of the popover, and a button that saves the current setup.
struct ProfileBarView: View {
    static let height: CGFloat = 28

    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.goBackToControlCenter) private var goBack
    @State private var isNaming = false
    @State private var newName = ""
    @FocusState private var isNameFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            if isNaming {
                nameField
            } else {
                if state.profiles.isEmpty {
                    Text("Profiles")
                        .font(.sectionTitle)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                    Spacer()
                } else {
                    chips
                }
                Button("Save Current Setup as Profile", systemImage: "plus") { setNaming(true) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(IconButtonStyle())
                    .help("Save Current Setup as Profile")
            }
        }
        .frame(height: Self.height)
        .contentShape(Rectangle())
        // Buttons take their own clicks first.
        .onTapGesture { goBack?() }
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(state.profiles) { profile in
                    let isActive = profile.id == state.activeProfileID
                    Button {
                        withAnimation(reduceMotion ? nil : .tuneBar) { state.activateProfile(id: profile.id) }
                    } label: {
                        Label(profile.name, systemImage: profile.symbolName).lineLimit(1)
                    }
                    .buttonStyle(ProfileChipStyle(isActive: isActive))
                    .opacity(profile.isEmpty ? 0.6 : 1)
                    .help(profile.isEmpty ? "Not set up yet. Click to save the current setup in \(profile.name)." : "")
                    .accessibilityHint(profile.isEmpty ? "Not set up yet. Saves the current setup." : "")
                    .accessibilityAddTraits(isActive ? .isSelected : [])
                    .contextMenu {
                        Button("Update with Current Setup") { state.captureProfile(id: profile.id) }
                    }
                }
            }
        }
        .scrollIndicators(.never)
        .scrollClipDisabled()
        .clipShape(Rectangle().inset(by: -2))
    }

    private var nameField: some View {
        HStack(spacing: 6) {
            TextField("Profile Name", text: $newName)
                .textFieldStyle(.plain)
                .font(.itemName)
                .focused($isNameFocused)
                .onSubmit(save)
                .onExitCommand { setNaming(false) }
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Color.primary.opacity(0.12), in: Capsule())
            Button("Cancel", systemImage: "xmark") { setNaming(false) }
                .buttonStyle(IconButtonStyle())
            Button("Save Profile", systemImage: "checkmark", action: save)
                .buttonStyle(IconButtonStyle())
                .disabled(trimmedName.isEmpty)
        }
        .labelStyle(.iconOnly)
        .onAppear { isNameFocused = true }
    }

    private var trimmedName: String { newName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !trimmedName.isEmpty else { return }
        state.createProfile(name: trimmedName, symbolName: "slider.horizontal.3")
        setNaming(false)
    }

    private func setNaming(_ naming: Bool) {
        newName = ""
        withAnimation(reduceMotion ? nil : .tuneBar) { isNaming = naming }
    }
}

private struct ProfileChipStyle: ButtonStyle {
    let isActive: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isActive ? Color.black.opacity(0.8) : .primary)
            .padding(.horizontal, 10)
            .frame(maxWidth: 160)
            .frame(height: 28)
            .background {
                Capsule()
                    .fill(isActive ? Color.white : .primary.opacity(configuration.isPressed ? 0.2 : 0.1))
                    .shadow(color: .black.opacity(isActive ? 0.2 : 0), radius: 1, y: 0.5)
            }
            .overlay {
                if contrast == .increased { Capsule().strokeBorder(Color.primary.opacity(0.5)) }
            }
            .contentShape(Capsule())
            .fixedSize()
    }
}
