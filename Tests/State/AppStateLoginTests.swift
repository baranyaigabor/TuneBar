import Foundation
import Testing

@MainActor @Suite struct AppStateLoginTests {
    private let directory: TemporaryDirectory
    init() throws { directory = try TemporaryDirectory() }

    @Test func launchAtLoginFollowsTheSystem() {
        let launch = Launch(directory) { $0.login.isEnabled = true }
        #expect(launch.state.launchesAtLogin)
        launch.state.setLaunchesAtLogin(false)
        #expect(!launch.login.isEnabled)
        #expect(!launch.state.launchesAtLogin)
        launch.login.isEnabled = true
        launch.state.setPopoverVisible(true)
        #expect(launch.state.launchesAtLogin)
    }

    @Test func failedLaunchAtLoginShowsTheRealStatusAndTheReason() {
        let launch = Launch(directory)
        launch.login.error = SystemLoginItem.LoginItemError.needsApproval
        launch.state.setLaunchesAtLogin(true)
        #expect(!launch.state.launchesAtLogin)
        #expect(launch.state.launchAtLoginError?.contains("Login Items") == true)
        launch.login.error = nil
        launch.state.setLaunchesAtLogin(true)
        #expect(launch.state.launchesAtLogin)
        #expect(launch.state.launchAtLoginError == nil)
    }
}
