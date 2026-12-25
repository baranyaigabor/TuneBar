import SwiftUI

/// The menu bar window. Everything keeps its height except the app mixer, which scrolls.
struct ControlCenterPopover: View {
    @Environment(AppState.self) private var state

    var body: some View {
        CappedHeightLayout(maxHeight: Metrics.popoverMaxHeight) {
            VStack(spacing: Metrics.cardSpacing) {
                ProfileBarView()
                MasterOutputCard()
                MicrophoneCard()
                AppMixerListView()
                PopoverFooter()
            }
            .padding(Metrics.outerPadding)
        }
        .frame(width: Metrics.popoverWidth)
        // The window stays alive while closed; nobody sees the sliders follow the volume keys then.
        .transaction { if !state.isPopoverVisible { $0.disablesAnimations = true } }
    }
}

/// Gives the content its ideal height up to a limit, so the window hugs short lists.
private struct CappedHeightLayout: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: ideal.width, height: min(ideal.height, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct PopoverFooter: View {
    var body: some View {
        HStack {
            OpenSettingsButton()
            Spacer()
            Button("Quit TuneBar") { NSApp.terminate(nil) }
        }
        .buttonStyle(FooterButtonStyle())
    }
}

/// Used in the popover and in the app menu, which provides the Command-comma shortcut.
struct OpenSettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button("Settings…") {
            dismiss()
            openSettings()
            // Closing the popover hands focus back to the previous app, and the plain
            // activate() is then refused, which leaves Settings behind other windows.
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

private struct FooterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FooterButtonBody(configuration: configuration)
    }

    private struct FooterButtonBody: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .padding(.horizontal, 8)
                .frame(height: Metrics.iconButton)
                .background(Color.primary.opacity(configuration.isPressed ? 0.16 : isHovered ? 0.1 : 0), in: Capsule())
                .contentShape(Capsule())
                .onHover { isHovered = $0 }
        }
    }
}

#Preview {
    ControlCenterPopover().environment(AppState.preview())
}
