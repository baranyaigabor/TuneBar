import Foundation

/// One app launch. Create another with the same directory to test a relaunch.
@MainActor
struct Launch {
    let devices = PreviewDeviceController()
    let processes = PreviewProcessController()
    let login = InMemoryLoginItem()
    let reloads = Counter()
    let shared: SharedGroupStore
    let state: AppState

    init(_ directory: TemporaryDirectory, starts: Bool = true, configure: (Launch) -> Void = { _ in }) {
        shared = SharedGroupStore(directory: directory.url.appending(path: "Group"))
        var stores = AppStores(directory: directory.url.appending(path: "Support"))
        stores.shared = shared
        stores.loginItem = login
        stores.reloadControls = { [reloads] in reloads.increment() }
        state = AppState(devices: devices, processes: processes, meter: PreviewInputMeter(), stores: stores)
        configure(self)
        if starts { state.start() }
    }
}

let music = "com.apple.Music"
let safari = "com.apple.Safari"
let faceTime = "com.apple.FaceTime"
