import SwiftUI

extension Color {
    static let hnOrange = Color(red: 0xF9 / 255, green: 0x73 / 255, blue: 0x16 / 255)
}

extension View {
    /// Link pointer, and reports the URL to the hovered-link bar.
    func linkHover(_ url: URL) -> some View {
        modifier(LinkHover(url: url))
    }
}

struct LinkHover: ViewModifier {
    @Environment(AppState.self) private var appState
    let url: URL

    func body(content: Content) -> some View {
        content
            .pointerStyle(.link)
            .onHover { inside in
                if inside {
                    appState.hoveredURL = url
                } else if appState.hoveredURL == url {
                    appState.hoveredURL = nil
                }
            }
    }
}
