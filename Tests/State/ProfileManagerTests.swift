import Foundation
import Testing

@MainActor @Suite struct ProfileManagerTests {
    private let directory: TemporaryDirectory
    init() throws { directory = try TemporaryDirectory() }
    private func manager() -> ProfileManager { ProfileManager(directory: directory.url) }

    @Test func firstLaunchSeedsThreeProfiles() {
        let first = manager()
        #expect(first.profiles.map(\.name) == ["Work", "Gaming", "Music"])
        #expect(first.activeProfileID == nil)
        // Saved at once: the same profiles come back, not a new set.
        #expect(manager().profiles == first.profiles)
    }

    @Test func deletedDefaultsStayDeleted() {
        let first = manager()
        for profile in first.profiles { first.delete(id: profile.id) }
        first.flush()
        #expect(manager().profiles.isEmpty)
    }

    @Test func corruptFileDoesNotCountAsAFirstLaunch() throws {
        try Data("{".utf8).write(to: directory.url.appending(path: "profiles.json"))
        #expect(manager().profiles.isEmpty)
        #expect(manager().profiles.isEmpty)
    }

    @Test func profilesAndTheActiveOneRoundTrip() {
        let first = manager()
        let profile = AudioProfile(
            name: "Night", symbolName: "moon.fill", outputUID: "usb", inputUID: "mic",
            micLock: MicLockConfiguration(isEnabled: true, inputUID: "mic"),
            apps: ["music": AppAudioSettings(volume: 0.2, outputDeviceUID: "airpods")]
        )
        first.add(profile)
        first.activeProfileID = profile.id
        first.flush()
        #expect(manager().profiles.last == profile)
        #expect(manager().activeProfileID == profile.id)
    }

    @Test func deletingTheActiveProfileClearsIt() {
        let manager = manager()
        let id = manager.profiles[0].id
        manager.activeProfileID = id
        manager.delete(id: id)
        #expect(manager.activeProfileID == nil)
    }

    @Test func activeProfileThatDoesNotExistIsIgnored() {
        let first = manager()
        first.activeProfileID = UUID()
        first.flush()
        #expect(manager().activeProfileID == nil)
    }
}
