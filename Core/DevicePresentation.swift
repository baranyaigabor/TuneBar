import Foundation

extension AudioDevice {
    /// SF Symbol for the device. The name is checked first because AirPods models share a transport.
    func symbolName(asInput: Bool = false) -> String {
        let name = name.lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods pro") { return "airpodspro" }
        if name.contains("airpods") { return "airpods" }
        if name.contains("homepod") { return "homepod.fill" }
        if name.contains("iphone") { return "iphone" }
        if asInput, transport != .bluetooth { return "mic.fill" }
        return switch transport {
        case .builtIn: name.contains("macbook") ? "laptopcomputer" : "hifispeaker.fill"
        case .bluetooth: "headphones"
        case .hdmi, .displayPort: "display"
        case .airPlay: "airplayaudio"
        case .aggregate, .virtual: "square.stack.3d.up.fill"
        case .usb, .thunderbolt, .other: "hifispeaker.fill"
        }
    }
}

extension DevicePriorities {
    /// Devices in priority order, followed by known devices that have no priority yet.
    static func ordered(_ devices: [AudioDevice], by priority: [String]) -> [AudioDevice] {
        let byUID = Dictionary(devices.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        let ranked = priority.compactMap { byUID[$0] }
        let rankedUIDs = Set(priority)
        return ranked + devices.filter { !rankedUIDs.contains($0.uid) }
    }

    /// The saved order after the visible list was rearranged. UIDs without a known device stay, at the end.
    static func saved(visible: [AudioDevice], previous: [String]) -> [String] {
        let visibleUIDs = visible.map(\.uid)
        let shown = Set(visibleUIDs)
        return visibleUIDs + previous.filter { !shown.contains($0) }
    }
}

extension AudioProfile {
    private static let symbolTitles: KeyValuePairs = [
        "slider.horizontal.3": "Sliders", "briefcase.fill": "Work", "gamecontroller.fill": "Games",
        "music.note": "Music", "headphones": "Headphones", "video.fill": "Video Call",
        "mic.fill": "Microphone", "film.fill": "Movies", "house.fill": "Home", "moon.fill": "Night"
    ]

    static let symbolChoices = symbolTitles.map(\.key)

    static func symbolTitle(_ symbolName: String) -> String {
        symbolTitles.first { $0.key == symbolName }?.value ?? "Current Symbol"
    }

    /// "New Profile", then "New Profile 2" and so on.
    static func unusedName(among names: [String], base: String = "New Profile") -> String {
        let taken = Set(names)
        if !taken.contains(base) { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0) } ?? base
    }
}
