import Foundation
import Testing

@MainActor @Suite struct SettingsStoreTests {
    private let directory: TemporaryDirectory
    init() throws { directory = try TemporaryDirectory() }

    @Test func settingsRoundTrip() {
        let store = SettingsStore(directory: directory.url)
        #expect(store.isFirstLaunch)
        let value = StoredSettings(
            priorities: DevicePriorities(outputs: ["usb", "speakers"], inputs: ["mic"]),
            isAutoSwitchEnabled: false,
            micLock: MicLockConfiguration(isEnabled: true, inputUID: "mic"),
            knownDevices: [AudioDevice(uid: "usb", name: "Interface", transport: .usb, hasOutput: true, hasInput: true)]
        )
        store.value = value
        store.flush()

        let second = SettingsStore(directory: directory.url)
        #expect(!second.isFirstLaunch)
        #expect(second.value == value)
    }
}
