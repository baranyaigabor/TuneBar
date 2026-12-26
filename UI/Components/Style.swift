import SwiftUI

enum Metrics {
    /// As wide as the modules of Control Center.
    static let popoverWidth: CGFloat = 292
    static let popoverMaxHeight: CGFloat = 560
    static let outerPadding: CGFloat = 12
    static let cardSpacing: CGFloat = 10
    static let cardPadding: CGFloat = 12
    static let cardRadius: CGFloat = 14
    static let masterSlider: CGFloat = 24
    static let appSlider: CGFloat = 20
    /// Smallest click target for icon buttons.
    static let iconButton: CGFloat = 24
}

extension Font {
    static let sectionTitle = Font.system(size: 12, weight: .semibold)
    static let itemName = Font.system(size: 13, weight: .medium)
    static let metadata = Font.system(size: 11).monospacedDigit()
}

extension Animation {
    static let tuneBar = Animation.spring(response: 0.25, dampingFraction: 0.85)
}

extension View {
    func card() -> some View { modifier(CardStyle()) }
}

private struct CardStyle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
        content
            .padding(Metrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(colorScheme == .dark ? Color.white.opacity(0.08) : Color.primary.opacity(0.06), in: shape)
            .overlay {
                shape.strokeBorder(
                    Color.primary.opacity(contrast == .increased ? 0.5 : 0.08),
                    lineWidth: contrast == .increased ? 1 : 0.5
                )
            }
    }
}

/// A round button for a symbol, with the hover and press feedback of Control Center.
struct IconButtonStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, isOn: isOn)
    }

    private struct IconButtonBody: View {
        let configuration: Configuration
        let isOn: Bool
        @State private var isHovered = false
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            configuration.label
                .font(.system(size: 11, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isOn ? Color.black.opacity(0.75) : .primary)
                .frame(width: Metrics.iconButton, height: Metrics.iconButton)
                .background(fill, in: Circle())
                .overlay {
                    if contrast == .increased { Circle().strokeBorder(Color.primary.opacity(0.5)) }
                }
                .contentShape(Circle())
                .onHover { isHovered = $0 }
        }

        private var fill: Color {
            if isOn { return .white.opacity(configuration.isPressed ? 0.8 : 1) }
            return .primary.opacity(configuration.isPressed ? 0.24 : isHovered ? 0.18 : 0.12)
        }
    }
}
