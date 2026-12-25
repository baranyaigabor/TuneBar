import Testing

@Suite struct PresentationTests {
    @Test func upAndRightAreLouderInBothScrollDirections() {
        #expect(ScrollAdjustment(deltaX: 0, deltaY: -10, isPrecise: true, isNatural: true).fraction > 0)
        #expect(ScrollAdjustment(deltaX: 0, deltaY: 10, isPrecise: true, isNatural: false).fraction > 0)
        #expect(ScrollAdjustment(deltaX: 10, deltaY: 1, isPrecise: true, isNatural: true).fraction > 0)
        #expect(ScrollAdjustment(deltaX: -10, deltaY: 1, isPrecise: true, isNatural: false).fraction > 0)
    }

    @Test func levelsReadAsText() {
        #expect(LevelFormat.percent(0.604) == "60%")
        #expect(LevelFormat.percent(.nan) == "0%")
        #expect(LevelFormat.balance(0.001) == "Center")
        #expect(LevelFormat.balance(-0.4) == "Left 40%")
        #expect(LevelFormat.balance(1) == "Right 100%")
    }

    @Test func meterIsLogarithmicAndBounded() {
        #expect(LevelFormat.meterFraction(0) == 0)
        #expect(LevelFormat.meterFraction(1) == 1)
        #expect(LevelFormat.meterFraction(4) == 1)
        #expect(abs(LevelFormat.meterFraction(0.0316228) - 0.5) < 0.001)
    }

    private let devices = [device("a"), device("b"), device("c")]

    @Test func unrankedDevicesFollowTheRankedOnes() {
        #expect(DevicePriorities.ordered(devices, by: ["c", "gone", "a"]).map(\.uid) == ["c", "a", "b"])
    }

    @Test func reorderingKeepsUnknownDevices() {
        let visible = [devices[1], devices[0]]
        #expect(DevicePriorities.saved(visible: visible, previous: ["gone", "a", "b"]) == ["b", "a", "gone"])
    }

    @Test func newProfileNamesAreUnique() {
        #expect(AudioProfile.unusedName(among: []) == "New Profile")
        #expect(AudioProfile.unusedName(among: ["New Profile", "New Profile 2"]) == "New Profile 3")
    }

    @Test func deviceSymbolsFollowNameThenTransport() {
        #expect(Self.device("x", name: "Anna’s AirPods Pro", transport: .bluetooth).symbolName() == "airpodspro")
        #expect(Self.device("x", name: "WH-1000XM5", transport: .bluetooth).symbolName() == "headphones")
        #expect(Self.device("x", name: "LG HDR 4K", transport: .displayPort).symbolName() == "display")
        #expect(Self.device("x", name: "Scarlett", transport: .usb).symbolName(asInput: true) == "mic.fill")
    }

    private static func device(
        _ uid: String, name: String = "Device", transport: AudioTransport = .usb
    ) -> AudioDevice {
        AudioDevice(uid: uid, name: name, transport: transport, hasOutput: true, hasInput: true)
    }
}
