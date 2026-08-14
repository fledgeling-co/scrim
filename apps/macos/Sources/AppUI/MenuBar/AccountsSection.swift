import AppCore
import SwiftUI

/// The accounts list (`menubar-accounts.html`, clause 20).
///
/// Renders the **union** of account rows and this provider's domains, with no "active account"
/// mode: every domain is mounted simultaneously, each with its own Finder sidebar entry.
public struct AccountsSection: View {
    private let rows: [MenuBarAccountRow]
    private let onAdd: (() -> Void)?

    public init(rows: [MenuBarAccountRow], onAdd: (() -> Void)? = nil) {
        self.rows = rows
        self.onAdd = onAdd
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(MenuBarCopy.accountsTitle)
                        .font(.system(size: MenuBarMetrics.bodyType, weight: .semibold))
                        .foregroundStyle(ScrimColor.ink)
                    Text(MenuBarCopy.accountsSubtitle)
                        .font(.system(size: MenuBarMetrics.smallestType))
                        .foregroundStyle(ScrimColor.muted)
                }
                Spacer(minLength: 8)
                if let onAdd {
                    Button(MenuBarCopy.accountsAdd, action: onAdd)
                        .buttonStyle(MenuBarButtonStyle())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(ScrimColor.line2).frame(height: 1) }

            MenuBarSection {
                ForEach(rows) { row in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.title)
                                .font(.system(size: MenuBarMetrics.denseType, weight: .semibold))
                                .foregroundStyle(ScrimColor.ink)
                            Text(MenuBarCopy.accountDetail(row))
                                .font(.system(size: MenuBarMetrics.smallestType))
                                .foregroundStyle(ScrimColor.muted)
                        }
                        Spacer(minLength: 8)
                        MenuBarPill(text: MenuBarCopy.accountPill(row.pill), pill: row.pill)
                    }
                    .padding(.vertical, 6)
                }
            }

            MenuBarSection {
                MenuBarNotice(body: MenuBarCopy.accountsNotice)
            }
        }
    }
}

/// The signed-out surface (`menubar-signed-out.html`, clause 21).
///
/// A single `Sign in again` action that hands off to SCR-0002. This feature issues no auth call and
/// holds no token.
public struct SignedOutSection: View {
    private let bytesOnDisk: Int64?
    private let onSignIn: () -> Void

    public init(bytesOnDisk: Int64?, onSignIn: @escaping () -> Void) {
        self.bytesOnDisk = bytesOnDisk
        self.onSignIn = onSignIn
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuBarSection {
                MenuBarNotice(
                    tone: .bad,
                    title: MenuBarCopy.signedOutNoticeTitle,
                    body: MenuBarCopy.signedOutNoticeBody
                )
                Button(MenuBarCopy.signInAgain, action: onSignIn)
                    .buttonStyle(MenuBarPrimaryButtonStyle())
            }
            MenuBarSection {
                // Clause 21 — already-downloaded files stay put, and un-uploaded local changes are
                // kept.
                Text(MenuBarCopy.signedOutPreserved(bytesOnDisk: bytesOnDisk))
                    .font(.system(size: MenuBarMetrics.denseType))
                    .foregroundStyle(ScrimColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The attention section (`menubar-errors.html` **for layout only**, clause 22).
///
/// This feature owns the layout and the grouped presentation. SCR-0018 owns the classification and
/// every word: the group's title, body and action all arrive through `AttentionCopySupplying`.
public struct AttentionSection: View {
    private let groups: [AttentionGroup]
    private let onAction: (AttentionGroup) -> Void

    public init(groups: [AttentionGroup], onAction: @escaping (AttentionGroup) -> Void = { _ in }) {
        self.groups = groups
        self.onAction = onAction
    }

    public var body: some View {
        ForEach(groups) { group in
            MenuBarSection {
                MenuBarNotice(
                    // Rate limiting, automatic eviction and offline are normal operation, and
                    // presenting them as faults generates support load for a system working
                    // correctly.
                    tone: group.isFault ? .bad : .neutral,
                    title: group.copy.title,
                    body: group.copy.body
                )
                if let action = group.copy.actionTitle {
                    Button(action) { onAction(group) }
                        .buttonStyle(group.isFault ? AnyButtonStyle(MenuBarPrimaryButtonStyle()) : AnyButtonStyle(MenuBarButtonStyle()))
                }
            }
        }
    }
}

/// Type-erasing wrapper so a row can pick its button style without duplicating the row.
public struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView

    public init<S: ButtonStyle>(_ style: S) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }

    public func makeBody(configuration: Configuration) -> some View {
        make(configuration)
    }
}
