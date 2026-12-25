import SwiftUI

@main
struct TuneBarApp: App {
    @State private var state = AppState.live()

    var body: some Scene {
        MenuBarExtra("TuneBar", systemImage: "slider.horizontal.3") {
            Text("TuneBar")
        }
        .menuBarExtraStyle(.window)
        Settings { Text("TuneBar") }
    }
}
