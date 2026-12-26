import CoreGraphics
import Testing

/// Frames and clicks as recorded from Control Center on macOS 27.
@Suite struct SoundModuleTests {
    private let module = SoundModule(
        frame: CGRect(x: 1422, y: 453, width: 292, height: 64),
        controls: [
            CGRect(x: 1438, y: 488, width: 9, height: 13),
            CGRect(x: 1452, y: 484, width: 188, height: 22),
            CGRect(x: 1642, y: 487, width: 21, height: 15),
            CGRect(x: 1674, y: 482, width: 26, height: 26),
        ]
    )

    @Test(arguments: [
        CGPoint(x: 1700.5, y: 465.9), CGPoint(x: 1699.4, y: 477.4), // the arrow
        CGPoint(x: 1612.4, y: 462), CGPoint(x: 1588.4, y: 473.2), CGPoint(x: 1601.9, y: 477), // beside the title
        CGPoint(x: 1440, y: 467), // the title
    ])
    func opensWhereTheSystemPanelWould(click: CGPoint) {
        #expect(module.opensPanel(at: click))
    }

    @Test(arguments: [
        CGPoint(x: 1687, y: 495), // AirPlay
        CGPoint(x: 1550, y: 495), CGPoint(x: 1465, y: 487), // the slider and its knob
        CGPoint(x: 1442, y: 494), CGPoint(x: 1652, y: 494), // the speakers
        CGPoint(x: 1550, y: 440), CGPoint(x: 1454, y: 560), // other modules
    ])
    func leavesOtherClicksAlone(click: CGPoint) {
        #expect(!module.opensPanel(at: click))
    }
}

@Suite struct KeyboardShortcutTests {
    private let standard = KeyboardShortcut(key: 8, modifiers: .maskSecondaryFn)

    @Test func usesTheDefaultUntilTheUserChangesIt() {
        #expect(KeyboardShortcut(saved: nil, default: standard) == standard)
        #expect(KeyboardShortcut(saved: ["enabled": true], default: standard) == standard)
    }

    @Test func followsTheUsersChoice() {
        let saved: [String: Any] = ["enabled": true, "value": ["type": "standard", "parameters": [107, 40, 1_048_576]]]
        #expect(KeyboardShortcut(saved: saved, default: standard) == KeyboardShortcut(key: 40, modifiers: .maskCommand))
        #expect(KeyboardShortcut(saved: ["enabled": false], default: standard) == nil)
    }
}
