import SwiftUI

@main
struct HNReaderApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        Window("HNReader", id: "main") {
            ContentView()
                .environment(appState)
        }
        .defaultWindowPlacement { _, context in
            WindowPlacement(size: CGSize(width: 550, height: context.defaultDisplay.visibleRect.height))
        }
        .windowToolbarStyle(.unified(showsTitle: false))

        Settings {
            SettingsView()
                .environment(appState)
        }
    }
}
