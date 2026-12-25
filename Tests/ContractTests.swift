import Foundation
import Testing

@Suite struct ContractTests {
    @Test func outOfRangeSettingsAreClamped() {
        let settings = AppAudioSettings(volume: 9, balance: -.infinity).clamped
        #expect(settings.volume == 2)
        #expect(settings.balance == 0)
    }

    @Test func routingAloneIsNotNeutral() {
        #expect(AppAudioSettings().isNeutral)
        #expect(!AppAudioSettings(outputDeviceUID: "usb").isNeutral)
    }

    @Test(arguments: [SharedCommand.setMicMuted(true), .setMicLock(false), .switchProfile(UUID())])
    func commandsSurviveCoding(command: SharedCommand) throws {
        let data = try JSONEncoder().encode(command)
        #expect(try JSONDecoder().decode(SharedCommand.self, from: data) == command)
    }

    @MainActor @Test func updatingAnAppReachesTheEngine() {
        let engine = PreviewProcessController()
        let state = AppState(devices: PreviewDeviceController(), processes: engine, meter: PreviewInputMeter())
        state.updateApp("com.apple.Music") { $0.volume = 1.5 }
        #expect(engine.applied["com.apple.Music"]?.volume == 1.5)
    }
}
