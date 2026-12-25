import AppKit

/// Template images, so the menu bar picks the colour. Both have the same width,
/// so muting does not move the icons next to it.
@MainActor
enum MenuBarIcon {
    static let normal = image(named: "MenuBarIcon") ?? symbol("slider.horizontal.3")
    static let microphoneMuted = symbol("mic.slash.fill")

    private static let size = NSSize(width: 30, height: 16)

    private static func image(named name: String) -> NSImage? {
        guard let image = NSImage(named: name)?.copy() as? NSImage else { return nil }
        image.size = size
        image.isTemplate = true
        return image
    }

    private static func symbol(_ name: String) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) ?? NSImage()
        let image = NSImage(size: size, flipped: false) { bounds in
            symbol.draw(in: NSRect(
                x: bounds.midX - symbol.size.width / 2,
                y: bounds.midY - symbol.size.height / 2,
                width: symbol.size.width,
                height: symbol.size.height
            ))
            return true
        }
        image.isTemplate = true
        return image
    }
}
