import AppCore
import Foundation
import SwiftUI

/// Spec R27 — the copy `auth-repair.html` carries. This screen is not a notification; it is
/// the only thing that restarts sync, so it names the account, says when the connection ended
/// and states what is preserved locally.
///
/// Revocation is never presented as an application fault (DESIGN.md § Writing): Google ended
/// the connection, and nothing has been lost.
public enum AuthRepairCopy {
    public static let badge = "repair"
    public static let title = "Sign in again to keep syncing"
    public static let signInButton = "Sign in"
    public static let removeAccountButton = "Remove this account…"

    public static func subtitle(email: String, endedAt: Date?, now: Date = Date()) -> String {
        guard let endedAt else { return "\(email) — Google ended the connection." }
        return "\(email) — Google ended the connection \(relativeAge(from: endedAt, to: now))."
    }

    /// The preserved-data sentence. Byte counts and pending-upload counts belong to the sync
    /// layer, which this feature does not ship — when they are unavailable the sentence keeps
    /// its promise without inventing a number.
    public static func preserved(bytesOnDisk: Int64?, pendingUploads: Int?) -> String {
        guard let bytesOnDisk, let pendingUploads, pendingUploads > 0 else {
            return "Nothing has been lost. Everything already on this Mac stays where it is, and anything waiting to upload will go up as soon as you sign in."
        }
        let size = ByteCountFormatter.string(fromByteCount: bytesOnDisk, countStyle: .file)
        let files = pendingUploads == 1 ? "1 file" : "\(pendingUploads) files"
        return "Nothing has been lost. \(size) is still on this Mac, and \(files) with changes are waiting to upload. They will go up as soon as you sign in."
    }

    static func relativeAge(from: Date, to: Date) -> String {
        let seconds = max(0, to.timeIntervalSince(from))
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 1
        formatter.allowedUnits = seconds < 3600 ? [.minute] : (seconds < 86_400 ? [.hour] : [.day])
        let measured = formatter.string(from: seconds) ?? "moments"
        return "\(measured) ago"
    }
}

/// Spec R27 — the repair screen.
public struct AuthRepairView: View {
    private let account: AccountRecord
    private let bytesOnDisk: Int64?
    private let pendingUploads: Int?
    private let now: Date
    private let onSignIn: () -> Void
    /// SCR-0004 owns account removal; the button renders only when a host supplies a handler.
    private let onRemoveAccount: (() -> Void)?

    public init(
        account: AccountRecord,
        bytesOnDisk: Int64? = nil,
        pendingUploads: Int? = nil,
        now: Date = Date(),
        onSignIn: @escaping () -> Void,
        onRemoveAccount: (() -> Void)? = nil
    ) {
        self.account = account
        self.bytesOnDisk = bytesOnDisk
        self.pendingUploads = pendingUploads
        self.now = now
        self.onSignIn = onSignIn
        self.onRemoveAccount = onRemoveAccount
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(AuthRepairCopy.badge)
                // Mono for state values (DESIGN.md § Type).
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(AuthPalette.muted)
            Text(AuthRepairCopy.title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(AuthPalette.ink)
            Text(
                AuthRepairCopy.subtitle(
                    email: account.email,
                    endedAt: account.connectionEndedAt,
                    now: now
                )
            )
            .font(.system(size: 13))
            .foregroundStyle(AuthPalette.ink)
            .fixedSize(horizontal: false, vertical: true)
            Text(AuthRepairCopy.preserved(bytesOnDisk: bytesOnDisk, pendingUploads: pendingUploads))
                .font(.system(size: 13))
                .foregroundStyle(AuthPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(AuthRepairCopy.signInButton, action: onSignIn)
                    .buttonStyle(LampButtonStyle())
                if let onRemoveAccount {
                    Button(AuthRepairCopy.removeAccountButton, action: onRemoveAccount)
                        .buttonStyle(QuietButtonStyle())
                }
            }
            .padding(.top, 4)
        }
        .padding(28)
        .frame(width: 460, alignment: .leading)
        .background(AuthPalette.panel)
    }
}
