import AppKit
import SwiftUI

/// The Control Center slider: a white capsule that ends in a round knob, with a symbol inside.
struct CapsuleSlider: View {
    /// Spoken by VoiceOver, for example "Output Volume".
    let label: String
    let value: Float
    var scale = SliderScale.volume
    var symbolName: String?
    var height = Metrics.masterSlider
    /// Shows the fill as inactive, for a muted source.
    var isDimmed = false
    var valueText: (Float) -> String = LevelFormat.percent
    let onChange: (Float) -> Void

    /// The value under the pointer. The audio device may report changes late, and following
    /// those reports during a drag would make the knob jump.
    @State private var dragValue: Float?
    @State private var grabOffset = 0.0
    @State private var scrollTarget = ScrollTarget()
    /// Resets by itself when the system cancels a drag, which never reaches `onEnded`.
    @GestureState private var isDragging = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    private var shownValue: Float { scale.clamped(dragValue ?? value) }

    var body: some View {
        GeometryReader { proxy in
            let track = SliderTrack(width: proxy.size.width, height: height)
            content(track)
                .contentShape(Capsule())
                .gesture(drag(track))
                .overlay {
                    ScrollCatcher(isEnabled: isEnabled) { share in
                        let change = share * (scale.range.upperBound - scale.range.lowerBound)
                        self.change(to: scrollTarget.moved(
                            by: change, from: value, in: scale, at: ProcessInfo.processInfo.systemUptime
                        ))
                    }
                }
        }
        .frame(height: height)
        .opacity(isEnabled ? 1 : 0.4)
        .contentShape(.focusEffect, Capsule())
        .focusable(isEnabled, interactions: .activate)
        .onKeyPress(keys: [.leftArrow, .downArrow, .rightArrow, .upArrow, .home, .end], phases: [.down, .repeat], action: handleKey)
        .onChange(of: isDragging) { if !isDragging { dragValue = nil } }
        .onChange(of: isEnabled) { dragValue = nil }
        .animation(dragValue == nil && !reduceMotion ? .tuneBar : nil, value: value)
        .accessibilityRepresentation {
            Slider(
                value: Binding(get: { value }, set: { change(to: $0) }),
                in: scale.range,
                step: scale.step
            ) { Text(label) }
            .accessibilityValue(valueText(shownValue))
            .disabled(!isEnabled)
        }
    }

    private func content(_ track: SliderTrack) -> some View {
        let center = track.knobCenter(at: scale.fraction(of: shownValue))
        let fill = fillExtent(track, knobCenter: center)
        return ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(contrast == .increased ? 0.25 : 0.12))
            Capsule()
                .fill(fillColor)
                .frame(width: fill.width)
                .offset(x: fill.start)
                .opacity(isDimmed && colorScheme == .dark ? 0.45 : 1)
            if let snapPoint = scale.snapPoint { tick(track, at: snapPoint, knobCenter: center) }
            Circle()
                .fill(.white)
                .overlay { Circle().strokeBorder(.black.opacity(contrast == .increased ? 0.6 : 0.08), lineWidth: contrast == .increased ? 1 : 0.5) }
                .shadow(color: .black.opacity(0.35), radius: 1, y: 0.5)
                .frame(width: height, height: height)
                .offset(x: center - height / 2)
            if let symbolName {
                Image(systemName: symbolName)
                    .font(.system(size: height * 0.46, weight: .medium))
                    .foregroundStyle(onFillColor.opacity(isSilent ? 0.45 : 0.65))
                    .padding(.leading, height * 0.25)
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            if contrast == .increased { Capsule().strokeBorder(Color.primary.opacity(0.6)) }
        }
    }

    private var isSilent: Bool { isDimmed || shownValue <= scale.range.lowerBound }

    /// A scale with negative values fills from its centre, others from the leading edge.
    private func fillExtent(_ track: SliderTrack, knobCenter: Double) -> (start: Double, width: Double) {
        guard scale.range.lowerBound < 0 else { return (0, knobCenter + height / 2) }
        let middle = track.knobCenter(at: scale.fraction(of: 0))
        return (min(middle, knobCenter) - height / 2, abs(knobCenter - middle) + height)
    }

    private func tick(_ track: SliderTrack, at point: Float, knobCenter: Double) -> some View {
        let x = track.knobCenter(at: scale.fraction(of: point))
        let isCovered = scale.range.lowerBound >= 0 && knobCenter > x
        return RoundedRectangle(cornerRadius: 0.5)
            .fill(isCovered ? onFillColor.opacity(0.3) : Color.primary.opacity(contrast == .increased ? 0.8 : 0.35))
            .frame(width: 1, height: height * 0.4)
            .offset(x: x - 0.5)
    }

    private var boost: Double { Double(scale.range.upperBound > 1 ? max(shownValue - 1, 0) : 0) }

    /// The system's high-contrast yellow and orange are dark in light mode.
    private var onFillColor: Color {
        boost > 0 && contrast == .increased && colorScheme == .light ? .white : .black
    }

    /// White up to 100%, then through yellow to orange as the boost grows.
    private var fillColor: Color {
        // Faded white disappears on a light card.
        if isDimmed, colorScheme == .light { return Color(white: 0.62) }
        return Color.white.mix(with: .yellow, by: min(boost * 4, 1)).mix(with: .orange, by: boost)
    }

    // MARK: Input

    private func drag(_ track: SliderTrack) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isDragging) { _, isDragging, _ in isDragging = true }
            .onChanged { gesture in
                if dragValue == nil {
                    grabOffset = track.grabOffset(at: gesture.startLocation.x, fraction: scale.fraction(of: value))
                }
                // A press on the knob alone must not move it.
                if grabOffset != 0, gesture.translation == .zero {
                    dragValue = value
                    return
                }
                let target = scale.snapped(scale.value(atFraction: track.fraction(at: gesture.location.x - grabOffset)))
                let previous = shownValue
                dragValue = target
                report(target, from: previous)
            }
            .onEnded { _ in dragValue = nil }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard isEnabled else { return .ignored }
        switch press.key {
        case .leftArrow, .downArrow: change(to: scale.stepped(value, by: -1))
        case .rightArrow, .upArrow: change(to: scale.stepped(value, by: 1))
        case .home: change(to: scale.range.lowerBound)
        case .end: change(to: scale.range.upperBound)
        default: return .ignored
        }
        return .handled
    }

    private func change(to newValue: Float) {
        report(scale.clamped(newValue), from: value)
    }

    private func report(_ newValue: Float, from oldValue: Float) {
        guard newValue != oldValue else { return }
        if scale.reachesDetent(from: oldValue, to: newValue) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        onChange(newValue)
    }
}

#Preview {
    @Previewable @State var volume: Float = 0.6
    @Previewable @State var boost: Float = 1.4
    @Previewable @State var balance: Float = -0.3
    VStack(spacing: 16) {
        CapsuleSlider(label: "Volume", value: volume, symbolName: "speaker.wave.2.fill") { volume = $0 }
        CapsuleSlider(label: "Boost", value: boost, scale: .boost, symbolName: "speaker.wave.3.fill", height: 20) { boost = $0 }
        CapsuleSlider(label: "Balance", value: balance, scale: .balance, height: 20, valueText: LevelFormat.balance) { balance = $0 }
    }
    .padding()
    .frame(width: 300)
}
