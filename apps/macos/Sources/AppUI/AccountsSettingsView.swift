import AppCore
import SwiftUI

/// R23/R24 — the copy for the Accounts list, held as constants so the screen and its test read
/// the same strings and a reword shows up as a diff rather than as quiet drift from the mocks.
///
/// `settings-accounts.html` is the authority. Two of its lines are not here on purpose: the item
/// count ("18,402 items syncing") and any storage figure come from SCR-0005 and SCR-0016, and the
/// rows render without them until those land.
public enum AccountsSettingsCopy {
    public static let title = "Accounts"
    public static let addAccountButton = "Add account…"
    /// The hint the mock ends on. It is also the guarantee R22 exists to make true: disconnecting
    /// one account's manager has no effect on another's.
    public static let footnote =
        "Each account gets its own entry in the Finder sidebar. They sync independently — pausing one does not pause the other."

    public static let signOutButton = "Sign out"
    public static let signInButton = "Sign in"
    public static let removeLocationButton = "Remove this location"
    public static let repairButton = "Repair this location"
    public static let finishRemovingButton = "Finish removing this account"
    /// R21a — an orphan has no account to name, and saying so is the row's whole content.
    public static let orphanTitle = "A location with no account"

    /// The "Location: …" line. The app-name prefix the mock draws is **unverified system
    /// behaviour** — nothing in the corpus or the SDK establishes how macOS composes the visible
    /// sidebar string from `displayName` — so the row states the location by its display name and
    /// the rendered string is confirmed by eye on first run (R5).
    public static func location(_ displayName: String) -> String {
        "Location: \(displayName)"
    }

    public static func status(for state: AccountRow.State) -> String {
        switch state {
        case .syncing:
            return "syncing"
        case .signedOut:
            // The mock's wording. It says what is true of the user's files, not of our engine.
            return "signed out · local files kept"
        case .turnedOffInSystemSettings:
            return "turned off in System Settings"
        case .unregisterable:
            return "not showing in Finder"
        case .removalInterrupted:
            return "removal unfinished"
        case .orphanedLocation:
            return "no account signed in"
        }
    }

    /// The sentence under a row that is not in its ordinary state.
    ///
    /// DESIGN.md — copy names the fix and never blames the user. Every one of these describes
    /// what happened to the user's Drive and this Mac, and none of them mentions a sync engine,
    /// a domain, or a File Provider.
    public static func explanation(for state: AccountRow.State) -> String? {
        switch state {
        case .syncing:
            return nil
        case .signedOut:
            return "Files already downloaded stay on this Mac. Sign in to start syncing again."
        case .turnedOffInSystemSettings:
            return "This location is turned off in System Settings › General › Login Items & Extensions › File Providers. Turning it on there brings it back in Finder."
        case .unregisterable:
            return "Finder can't show this location yet, usually because an older copy of it is still on this Mac. Repairing replaces it; downloaded files are kept."
        case .removalInterrupted:
            return "Removing this account stopped partway. Finishing picks up where it left off — it does not start over."
        case .orphanedLocation:
            return "This location has no account behind it. Removing it keeps the files already downloaded."
        }
    }
}

/// R23 — Settings → Accounts.
///
/// The rows come from `AccountsRowModel`, which reads the **union** of account records and
/// registered domains. That is what makes the repair row reachable: `NSFileWriteFileExistsError`
/// is precisely the case where the domain is not registered, so a screen built from `getDomains`
/// alone could never show the row offering to fix it.
///
/// There is no account switcher, no "current account", and no control that unmounts one account
/// to see another — the domain *is* the sidebar entry, so multi-account is add and remove.
public struct AccountsSettingsView: View {
    private let rows: [AccountRow]
    private let onSignIn: (AccountRow) -> Void
    private let onSignOut: (AccountRow) -> Void
    private let onRemove: (AccountRow) -> Void
    private let onRepair: (AccountRow) -> Void
    private let onAddAccount: () -> Void

    public init(
        rows: [AccountRow],
        onSignIn: @escaping (AccountRow) -> Void,
        onSignOut: @escaping (AccountRow) -> Void,
        onRemove: @escaping (AccountRow) -> Void,
        onRepair: @escaping (AccountRow) -> Void,
        onAddAccount: @escaping () -> Void
    ) {
        self.rows = rows
        self.onSignIn = onSignIn
        self.onSignOut = onSignOut
        self.onRemove = onRemove
        self.onRepair = onRepair
        self.onAddAccount = onAddAccount
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(AccountsSettingsCopy.title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(AuthPalette.ink)

            VStack(spacing: 0) {
                ForEach(rows) { row in
                    AccountRowView(
                        row: row,
                        onSignIn: onSignIn,
                        onSignOut: onSignOut,
                        onRemove: onRemove,
                        onRepair: onRepair
                    )
                    if row.id != rows.last?.id {
                        Divider().overlay(AuthPalette.sunk)
                    }
                }
            }
            .background(AuthPalette.panel)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            Button(AccountsSettingsCopy.addAccountButton, action: onAddAccount)
                .buttonStyle(QuietButtonStyle())

            Text(AccountsSettingsCopy.footnote)
                .font(.system(size: 12))
                .foregroundStyle(AuthPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 560, alignment: .leading)
        .background(AuthPalette.paper)
    }
}

private struct AccountRowView: View {
    let row: AccountRow
    let onSignIn: (AccountRow) -> Void
    let onSignOut: (AccountRow) -> Void
    let onRemove: (AccountRow) -> Void
    let onRepair: (AccountRow) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.email ?? AccountsSettingsCopy.orphanTitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AuthPalette.ink)
                HStack(spacing: 6) {
                    Text(AccountsSettingsCopy.location(row.email ?? row.domainIdentifier.rawValue))
                        .font(.system(size: 12))
                        .foregroundStyle(AuthPalette.muted)
                    Text("·").foregroundStyle(AuthPalette.muted)
                    // Per-row state is always mono — it is a status vocabulary, not prose
                    // (DESIGN.md § Type).
                    Text(AccountsSettingsCopy.status(for: row.state))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(AuthPalette.muted)
                }
                if let explanation = AccountsSettingsCopy.explanation(for: row.state) {
                    Text(explanation)
                        .font(.system(size: 12))
                        .foregroundStyle(AuthPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            action
        }
        .padding(14)
    }

    @ViewBuilder
    private var action: some View {
        switch row.state {
        case .syncing:
            Button(AccountsSettingsCopy.signOutButton) { onSignOut(row) }
                .buttonStyle(QuietButtonStyle())
        case .signedOut:
            Button(AccountsSettingsCopy.signInButton) { onSignIn(row) }
                .buttonStyle(LampButtonStyle())
        case .turnedOffInSystemSettings:
            // R24 — no button. The switch is System Settings', it is `readonly` to us, and an
            // action here could only ever remove and re-add the replica the user still has.
            EmptyView()
        case .unregisterable:
            Button(AccountsSettingsCopy.repairButton) { onRepair(row) }
                .buttonStyle(LampButtonStyle())
        case .removalInterrupted:
            Button(AccountsSettingsCopy.finishRemovingButton) { onRepair(row) }
                .buttonStyle(LampButtonStyle())
        case .orphanedLocation:
            // R21a — Remove, and **no** re-add. Re-adding an orphan makes a second orphan.
            Button(AccountsSettingsCopy.removeLocationButton) { onRemove(row) }
                .buttonStyle(QuietButtonStyle())
        }
    }
}
