import SwiftUI

/// The menu bar window. Everything keeps its height except the app mixer, which scrolls.
struct ControlCenterPopover: View {
    @Environment(AppState.self) private var state
    @Environment(\.goBackToControlCenter) private var goBack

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
            .background(alignment: .top) { backArea }
        }
        .frame(width: Metrics.popoverWidth)
        // The window stays alive while closed; nobody sees the sliders follow the volume keys then.
        .transaction { if !state.isPopoverVisible { $0.disablesAnimations = true } }
    }

    /// The empty parts around the profiles, where the title of the system's own panels is.
    @ViewBuilder private var backArea: some View {
        if let goBack {
            Color.clear
                .frame(height: Metrics.outerPadding + ProfileBarView.height + Metrics.cardSpacing)
                .contentShape(Rectangle())
                .onTapGesture(perform: goBack)
        }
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

/// Icon-only buttons. Their names stay in the tooltip and for VoiceOver.
private struct PopoverFooter: View {
    var body: some View {
        HStack {
            OpenSettingsButton(iconOnly: true)
            Spacer()
            Button("Quit TuneBar", systemImage: "power") { NSApp.terminate(nil) }
                .labelStyle(.iconOnly)
                .help("Quit TuneBar")
        }
        .buttonStyle(IconButtonStyle())
    }
}

private struct ClosePopoverKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

private struct GoBackKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
    /// Returns to Control Center, when the popover was opened from its Sound module.
    var goBackToControlCenter: (@MainActor () -> Void)? {
        get { self[GoBackKey.self] }
        set { self[GoBackKey.self] = newValue }
    }

    /// Closes the popover where `dismiss` cannot, in a window that SwiftUI did not open.
    var closePopover: @MainActor () -> Void {
        get { self[ClosePopoverKey.self] }
        set { self[ClosePopoverKey.self] = newValue }
    }
}

/// Used in the popover and in the app menu, which provides the Command-comma shortcut.
struct OpenSettingsButton: View {
    var iconOnly = false

    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closePopover) private var closePopover

    var body: some View {
        Button {
            dismiss()
            closePopover()
            openSettings()
            // Closing the popover hands focus back to the previous app, and the plain
            // activate() is then refused, which leaves Settings behind other windows.
            NSApp.activate(ignoringOtherApps: true)
        } label: {
            if iconOnly {
                Label("Settings…", systemImage: "gearshape").labelStyle(.iconOnly)
            } else {
                Text("Settings…")
            }
        }
        .help("Settings")
    }
}

#Preview {
    ControlCenterPopover().environment(AppState.preview())
}
