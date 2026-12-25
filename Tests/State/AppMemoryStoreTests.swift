import Foundation
import Testing

@MainActor @Suite struct AppMemoryStoreTests {
    private let directory: TemporaryDirectory
    init() throws { directory = try TemporaryDirectory() }
    private func store() -> AppMemoryStore { AppMemoryStore(directory: directory.url) }

    @Test func settingsPinHideAndNameRoundTrip() {
        let settings = AppAudioSettings(volume: 1.6, isMuted: true, balance: -0.5, isMono: true, outputDeviceUID: "usb")
        let first = store()
        first.setSettings(settings, for: "music")
        first.setPinned(true, bundleID: "music")
        first.setHidden(true, bundleID: "chimes")
        first.setName("Music", for: "music")
        first.setName("Chimes", for: "chimes")
        first.flush()

        let second = store()
        #expect(second.settings(for: "music") == settings)
        #expect(second.pinned == ["music"])
        #expect(second.hidden == ["chimes"])
        #expect(second.name(for: "music") == "Music")
        #expect(second.name(for: "chimes") == "Chimes")
    }

    @Test func forgottenAppLeavesNoEntry() {
        let store = store()
        store.setSettings(AppAudioSettings(volume: 0.5), for: "music")
        store.setPinned(true, bundleID: "music")
        store.setSettings(.neutral, for: "music")
        #expect(store.entries["music"] != nil)
        store.setPinned(false, bundleID: "music")
        #expect(store.entries.isEmpty)
    }

    @Test func nameAloneIsNotRemembered() {
        let store = store()
        store.setName("Music", for: "music")
        #expect(store.entries.isEmpty)
        #expect(store.name(for: "music") == nil)
    }

    @Test func outOfRangeValuesOnDiskAreClamped() throws {
        let json = """
        {"version":1,"value":{"music":{"isPinned":false,"isHidden":false,
        "settings":{"volume":50,"isMuted":false,"balance":-9,"isMono":false}}}}
        """
        try Data(json.utf8).write(to: directory.url.appending(path: "apps.json"))
        #expect(store().settings(for: "music") == AppAudioSettings(volume: 2, balance: -1))
    }
}
