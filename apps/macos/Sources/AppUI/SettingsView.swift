import AppCore
import SwiftUI

/// Settings window surface hosting Accounts, Google Docs, and Advanced tabs.
///
/// Integrates `AccountsSettingsView`, `WorkspaceDocsSettingsView`, `AdvancedSettingsView`,
/// and their respective dialogs (`RemoveAccountDialog`, `RebuildConfirmationView`,
/// and `PreservedLocationRow`).
public struct SettingsView: View {
    @Bindable private var auth: AuthEnvironment
    @State private var selectedTab: SettingsTab = .accounts
    @State private var accountToRemove: AccountRow?
    @State private var removalPreservedURL: URL?
    @State private var removalPreservedEmail: String?
    @State private var isAddingAccount: Bool = false
    @State private var isRebuildConfirmPresented: Bool = false
    @State private var exportFamily: ExportFamily = .openDocument
    @State private var advancedState: AdvancedSettingsView.State

    public enum SettingsTab: String, CaseIterable, Identifiable {
        case accounts = "Accounts"
        case workspaceDocs = "Google Docs"
        case advanced = "Advanced"

        public var id: String { rawValue }

        public var icon: String {
            switch self {
            case .accounts: return "person.2"
            case .workspaceDocs: return "doc.text"
            case .advanced: return "gearshape.2"
            }
        }
    }

    public init(
        auth: AuthEnvironment,
        advancedState: AdvancedSettingsView.State? = nil
    ) {
        self.auth = auth
        _advancedState = State(
            initialValue: advancedState ?? AdvancedSettingsView.State(
                appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
                appBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1",
                osVersion: ProcessInfo.processInfo.operatingSystemVersionString
            )
        )
    }

    public var body: some View {
        TabView(selection: $selectedTab) {
            accountsTab
                .tabItem {
                    Label(SettingsTab.accounts.rawValue, systemImage: SettingsTab.accounts.icon)
                }
                .tag(SettingsTab.accounts)

            workspaceDocsTab
                .tabItem {
                    Label(SettingsTab.workspaceDocs.rawValue, systemImage: SettingsTab.workspaceDocs.icon)
                }
                .tag(SettingsTab.workspaceDocs)

            advancedTab
                .tabItem {
                    Label(SettingsTab.advanced.rawValue, systemImage: SettingsTab.advanced.icon)
                }
                .tag(SettingsTab.advanced)
        }
        .frame(minWidth: 560, minHeight: 400)
    }

    // MARK: - Tabs

    @ViewBuilder
    private var accountsTab: some View {
        let rows = accountRows
        if rows.isEmpty || isAddingAccount {
            VStack(alignment: .leading, spacing: 14) {
                if !rows.isEmpty {
                    Button("← Back to accounts") {
                        isAddingAccount = false
                    }
                    .buttonStyle(QuietButtonStyle())
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                }
                AuthSurface(environment: auth)
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if let email = removalPreservedEmail {
                    PreservedLocationRow(
                        email: email,
                        preservedLocation: removalPreservedURL,
                        onReveal: { url in
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    )
                }
                AccountsSettingsView(
                    rows: rows,
                    onSignIn: { row in
                        auth.startRepair(account: row.id)
                    },
                    onSignOut: { _ in
                        // Sign out marks record signedOut
                    },
                    onRemove: { row in
                        accountToRemove = row
                    },
                    onRepair: { row in
                        auth.startRepair(account: row.id)
                    },
                    onAddAccount: {
                        isAddingAccount = true
                        auth.startSignIn()
                    }
                )
            }
            .sheet(item: $accountToRemove) { row in
                RemoveAccountDialog(
                    email: row.email ?? row.domainIdentifier.rawValue,
                    onCancel: { accountToRemove = nil },
                    onRemove: { _ in
                        removalPreservedEmail = row.email ?? row.domainIdentifier.rawValue
                        accountToRemove = nil
                    }
                )
            }
        }
    }

    private var workspaceDocsTab: some View {
        WorkspaceDocsSettingsView(
            exportFamily: exportFamily,
            onSelectExportFamily: { exportFamily = $0 }
        )
    }

    private var advancedTab: some View {
        AdvancedSettingsView(
            state: advancedState,
            onCollectReport: {
                // Collect diagnostics report
            },
            onToggleAlsoReportToApple: { also in
                advancedState.alsoReportToApple = also
            },
            onRebuild: {
                isRebuildConfirmPresented = true
            },
            onSetVerboseLogging: { active in
                advancedState.verboseLogging = active ? VerboseLoggingWindow(expiresAt: Date().addingTimeInterval(86400)) : .off
            },
            onRemoveStaleLocation: { stale in
                advancedState.staleLocations.removeAll(where: { $0.id == stale.id })
            }
        )
        .sheet(isPresented: $isRebuildConfirmPresented) {
            RebuildConfirmationView(
                onConfirm: {
                    isRebuildConfirmPresented = false
                },
                onCancel: {
                    isRebuildConfirmPresented = false
                }
            )
        }
    }

    private var accountRows: [AccountRow] {
        let accounts = auth.state.accounts
        return AccountsRowModel.rows(
            accounts: accounts.map { AccountSnapshot(record: $0) },
            domains: []
        )
    }
}
