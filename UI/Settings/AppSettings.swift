import SwiftUI

struct AppSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if state.hiddenApps.isEmpty {
            ContentUnavailableView(
                "No Hidden Apps",
                systemImage: "eye",
                description: Text("To hide an app from the mixer, Control-click it and choose Hide.")
            )
        } else {
            Form {
                Section("Hidden Apps") {
                    ForEach(state.hiddenApps) { app in
                        HStack(spacing: 10) {
                            AppIcon(bundleID: app.bundleID, size: 24)
                            Text(app.name).font(.itemName).lineLimit(1)
                            Spacer()
                            Button("Show") { state.setHidden(false, bundleID: app.bundleID) }
                                .accessibilityLabel("Show \(app.name) in the mixer")
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}
