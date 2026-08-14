import AppCore
import AppUI
import SwiftUI

// Menu-bar agent app (LSUIElement is set in project.yml — no Dock icon).
// The MenuBarExtra is the primary surface; Settings gives a standard window.
//
// This shell stays thin on purpose: the auth object graph is `AppUI.AuthEnvironment`, which
// lives in the SPM package so `swift build` compiles it. Anything written here is only ever
// built by Xcode and would ship outside the gate.
@main
struct ScrimApp: App {
    @State private var auth = AuthEnvironment()

    var body: some Scene {
        MenuBarExtra("Scrim", systemImage: "circle.grid.2x2") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Scrim").font(.headline)
                if let account = auth.state.connectedAccount {
                    Text(account.email).foregroundStyle(.secondary)
                } else {
                    Text(AppCore.greeting).foregroundStyle(.secondary)
                }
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
            AuthSurface(environment: auth)
        }
    }
}
