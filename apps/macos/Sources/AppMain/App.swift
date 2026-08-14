import AppComposition
import AppCore
import AppUI
import SwiftUI

// Menu-bar agent app (LSUIElement is set in project.yml — no Dock icon).
// The MenuBarExtra is the primary surface; Settings gives a standard window, and the full transfer
// list is its own Window scene (SCR-0008 A4 — the mock draws a titlebar window, and a popover that
// can grow to hundreds of rows is the failure that avoids).
//
// This shell stays thin on purpose: the object graphs are `AppUI.AuthEnvironment` and
// `AppUI.MenuBarEnvironment`, and the graph *behind* them is `AppComposition.HostComposition`,
// all of which live in the SPM package so `swift build` compiles them. Anything written here is
// only ever built by Xcode and would ship outside the gate — which is exactly why SCR-0020 put
// the composition root in a package target rather than in this file.
//
// **Quitting does not stop sync.** The extension is the engine; this app observes and commands it.
// There is deliberately no `disconnect`, no domain mutation and no teardown on termination
// (SCR-0020 R9) — and deliberately no termination hook to put one in, which SCR-0008 clause 2's
// source scan and SCR-0020 AC6 both assert.
@main
struct ScrimApp: App {
    // `static` because the two environments below are built from it, and a stored property cannot
    // read another stored property's value during initialisation.
    private static let composition = HostComposition.attempt()

    @State private var auth = AuthEnvironment(
        records: ScrimApp.composition.accountRecords,
        // SCR-0020 R5 — sign-in writes the record, then registers the Finder location. The hook is
        // resolved by `Outcome` rather than written here, so nothing reads a main-actor property
        // from inside a `@Sendable` closure.
        onSignedIn: ScrimApp.composition.onSignedIn
    )
    @State private var menuBar = MenuBarEnvironment(accountStore: ScrimApp.composition.accountRecords)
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
                // SCR-0020 R8. `revealInFinder` resolves the location through
                // `NSFileProviderManager.getUserVisibleURL` rather than constructing a path.
                onOpenInFinder: {
                    Task {
                        guard case let .ready(graph) = Self.composition else { return }
                        await graph.revealInFinder()
                    }
                },
                // R8. The browser opening *is* the feedback; the phase is carried on the auth
                // surface in Settings, which is where a failure is explained.
                onSignIn: { auth.startSignIn() }
            )
            .task {
                menuBar.start()
                if case let .ready(graph) = Self.composition {
                    // R7 — the launch reconciliation SCR-0004 built and nothing called.
                    await graph.runLaunchTasks()
                }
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
