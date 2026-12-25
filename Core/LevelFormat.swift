import Foundation

enum LevelFormat {
    static func percent(_ value: Float) -> String {
        guard value.isFinite else { return "0%" }
        return "\(Int((value * 100).rounded()))%"
    }

    static func balance(_ value: Float) -> String {
        let amount = value.isFinite ? Int((value * 100).rounded()) : 0
        if amount == 0 { return "Center" }
        return amount < 0 ? "Left \(-amount)%" : "Right \(amount)%"
    }

    /// Position on a level meter. Loudness is logarithmic, so the meter covers -60...0 dB.
    static func meterFraction(_ linear: Float) -> Float {
        guard linear.isFinite, linear > 0 else { return 0 }
        return min(max(1 + 20 * log10(linear) / 60, 0), 1)
    }

    static func speakerSymbol(volume: Float, isMuted: Bool) -> String {
        if isMuted || volume <= 0 { return "speaker.slash.fill" }
        if volume < 0.34 { return "speaker.wave.1.fill" }
        return volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}
