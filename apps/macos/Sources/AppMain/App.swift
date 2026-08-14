import SwiftUI
import AppCore

// Menu-bar agent app (LSUIElement is set in project.yml — no Dock icon).
// The MenuBarExtra is the primary surface; Settings gives a standard window.
@main
struct ScrimApp: App {
    var body: some Scene {
        MenuBarExtra("Scrim", systemImage: "circle.grid.2x2") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Scrim").font(.headline)
                Text(AppCore.greeting).foregroundStyle(.secondary)
                Divider()
                SettingsLink { Text("Settings…") }
                Button("Quit Scrim") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .padding(12)
            .frame(width: 260)
        }
        .menuBarExtraStyle(.window)

        Settings {
            Form { Text("Scrim settings") }.padding(24).frame(width: 380)
        }
    }
}
