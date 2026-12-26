import Foundation
import WidgetKit

/// Everything outside the audio engine that `AppState` reads from or writes to.
@MainActor
struct AppStores {
    var memory: AppMemoryStore
    var profiles: ProfileManager
    var settings: SettingsStore
    /// `nil` cuts the connection to Control Center.
    var shared: SharedGroupStore?
    var loginItem: any LoginItemControlling
    var reloadControls: @MainActor () -> Void

    /// The user's real data. Only the running app may use this.
    static func live() -> AppStores {
        var stores = AppStores(directory: .applicationSupportDirectory.appending(path: "TuneBar"))
        let shared = SharedGroupStore()
        // Builds without a signing team have no App Group, and so no Control Center.
        stores.shared = shared.isAvailable ? shared : nil
        stores.loginItem = SystemLoginItem()
        stores.reloadControls = {
            guard #available(macOS 26, *) else { return }
            for kind in SharedControlKind.stateful { ControlCenter.shared.reloadControls(ofKind: kind) }
        }
        return stores
    }

    /// Nothing is read or written. For previews and tests.
    static func inMemory() -> AppStores { AppStores(directory: nil) }

    /// Files in `directory`, without Control Center or the login item.
    init(directory: URL?) {
        memory = AppMemoryStore(directory: directory)
        profiles = ProfileManager(directory: directory)
        settings = SettingsStore(directory: directory)
        shared = nil
        loginItem = InMemoryLoginItem()
        reloadControls = {}
    }

    func flush() {
        memory.flush()
        profiles.flush()
        settings.flush()
    }
}
