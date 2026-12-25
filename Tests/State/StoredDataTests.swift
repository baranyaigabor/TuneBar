import Foundation
import Testing

/// Files written by an older or slightly newer version must not cost the user their settings.
@MainActor @Suite struct StoredDataTests {
    private let directory: TemporaryDirectory
    init() throws { directory = try TemporaryDirectory() }

    private func write(_ value: String, to name: String) throws {
        try Data(#"{"version":1,"value":\#(value)}"#.utf8).write(to: directory.url.appending(path: name))
    }

    @Test func missingFieldsGetTheirDefaults() throws {
        try write(#"{"a":{"settings":{"volume":0.3}},"b":{"isPinned":true,"future":1}}"#, to: "apps.json")
        let store = AppMemoryStore(directory: directory.url)
        #expect(store.settings(for: "a") == AppAudioSettings(volume: 0.3))
        #expect(store.isPinned("b"))
    }

    @Test func oneBadDeviceDoesNotCostTheOthers() throws {
        let devices = """
        [{"uid":"new","name":"New","transport":"telepathy","hasOutput":true,"hasInput":false},{"name":"No UID"}]
        """
        try write(#"{"micLock":{"isEnabled":true},"priorities":{"outputs":["new"]},"knownDevices":\#(devices)}"#, to: "settings.json")
        let store = SettingsStore(directory: directory.url)
        #expect(!store.isFirstLaunch)
        #expect(store.value.micLock.isEnabled)
        #expect(store.value.priorities.outputs == ["new"])
        #expect(store.value.knownDevices.map(\.transport) == [.other])
    }

    @Test func oneBadProfileDoesNotCostTheOthers() throws {
        let id = UUID()
        try write(#"{"profiles":[{"name":"No ID"},{"id":"\#(id)","name":"Work"}],"activeProfileID":"\#(id)"}"#, to: "profiles.json")
        let store = ProfileManager(directory: directory.url)
        #expect(store.profiles.map(\.name) == ["Work"])
        #expect(store.activeProfileID == id)
    }

    @Test func corruptSettingsAreNotAFirstLaunch() throws {
        try Data("{".utf8).write(to: directory.url.appending(path: "settings.json"))
        #expect(!SettingsStore(directory: directory.url).isFirstLaunch)
    }
}
