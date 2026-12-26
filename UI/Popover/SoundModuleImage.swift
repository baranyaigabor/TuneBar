import SwiftUI

/// The content of the Sound module in Control Center, as macOS 27 draws it. TuneBar shows it only
/// while its menu grows out of that module or shrinks back into it.
struct SoundModuleImage: View {
    static let size = CGSize(width: 292, height: 64)

    @Environment(AppState.self) private var state

    var body: some View {
        ZStack(alignment: .topLeading) {
            Text("Sound")
                .font(.system(size: 13, weight: .semibold))
                .offset(x: 16, y: 10)
            symbol("speaker.fill", size: 13).position(x: 20.5, y: 41.5)
            Capsule().fill(.primary.opacity(0.15))
                .overlay(alignment: .leading) { Capsule().fill(.primary).frame(width: 180 * CGFloat(volume)) }
                .frame(width: 180, height: 4)
                .position(x: 124, y: 42)
            symbol("speaker.wave.3.fill", size: 13).position(x: 230.5, y: 41.5)
            symbol("airplay.audio", size: 13)
                .frame(width: 26, height: 26)
                .background(.primary.opacity(0.2), in: Circle())
                .position(x: 265, y: 42)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var volume: Float { state.isOutputMuted ? 0 : min(max(state.outputVolume, 0), 1) }

    private func symbol(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size))
    }
}
