import AppCore
import AppUI
import SwiftUI

// Menu-bar agent app (LSUIElement is set in project.yml — no Dock icon).
// The MenuBarExtra is the primary surface; Settings gives a standard window, and the full transfer
// list is its own Window scene (SCR-0008 A4 — the mock draws a titlebar window, and a popover that
// can grow to hundreds of rows is the failure that avoids).
//
// This shell stays thin on purpose: the object graphs are `AppUI.AuthEnvironment` and
// `AppUI.MenuBarEnvironment`, which live in the SPM package so `swift build` compiles them.
// Anything written here is only ever built by Xcode and would ship outside the gate.
//
// **Quitting does not stop sync.** The extension is the engine; this app observes and commands it.
// There is deliberately no `disconnect`, no domain mutation and no teardown on termination.
@main
struct ScrimApp: App {
    @State private var auth = AuthEnvironment()
    @State private var menuBar = MenuBarEnvironment()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some Scene {
        MenuBarExtra {
            MenuBarSurface(
                state: menuBar.model.state,
                onPause: { Task { await menuBar.model.pause() } },
                onResume: { Task { await menuBar.model.resume() } },
                onRetryPartial: { Task { await menuBar.model.retryPartial() } },
                onCancel: { row in
                    Task {
                        await menuBar.model.dispatch(
                            .cancelTransfer(transferID: row.id),
                            domainID: row.domainID
                        )
                    }
                },
                onShowAllTransfers: { openWindow(id: TransfersScene.id) },
                onOpenInFinder: {},
                onSignIn: {}
            )
            .task {
                menuBar.start()
                await menuBar.model.refreshNow()
            }
        } label: {
            // Clause 24 — `syncing` is the only animated state, it is suspended whenever the user
            // has asked for less motion, and it is suspended when no transfer is in flight.
            StatusItemGlyph(
                state: menuBar.model.state.status,
                isAnimating: !reduceMotion && !menuBar.model.state.throughput.isIdle
            )
        }
        .menuBarExtraStyle(.window)

        Window(MenuBarCopy.transfersWindowTitle, id: TransfersScene.id) {
            TransfersWindow(
                groups: TransferGroups.group(rows: menuBar.model.state.transfers) { _ in
                    MenuBarCopy.unknownFailureReason
                },
                header: menuBar.model.state.header,
                onRetry: { failed in
                    Task {
                        await menuBar.model.dispatch(
                            .retryTransfer(transferID: failed.row.id),
                            domainID: failed.row.domainID
                        )
                    }
                }
            )
        }

        Settings {
            AuthSurface(environment: auth)
        }
    }
}

enum TransfersScene {
    static let id = "transfers"
}
