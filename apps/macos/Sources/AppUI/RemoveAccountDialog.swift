import AppCore
import SwiftUI

/// R12/R14/R17/R18 — the removal dialog's copy.
///
/// `settings-accounts-remove.html` is the design authority, and **two of its lines are
/// deliberately not implemented and one is deliberately reworded.**
///
/// - **The "2.7 GB" size line is omitted entirely** (R12). Computing it needs the materialized-set
///   enumerator and per-item sizes, which are SCR-0006 and SCR-0016 — both out of this feature's
///   scope. A figure that is silently wrong about how much disk a user is about to free is worse
///   than no figure, and a zero or a spinner is a figure.
/// - **The unsynced-item count is omitted** (R18) for the same reason: it needs the pending set,
///   which is SCR-0007. The *guarantee* is stated without the number, which is true
///   unconditionally and needs no data.
/// - **"Frees 2.7 GB. Everything remains in Google Drive." is not accurate and is replaced**
///   (R14). That option calls `removeDomain(.preserveDirtyUserData)`, which keeps items with
///   unsynced local changes — so the path frees less than the stated total and returns a
///   non-`nil` `preservedLocation` holding them. The mock needs this revision before it is used
///   again as a reference.
///
/// The dialog also does not promise more than the framework does. `.preserveDownloadedUserData`
/// keeps downloaded bytes, dirty or not; it does **not** contractually keep a dirty change that
/// was never downloaded. So the copy says downloaded copies are kept or freed according to the
/// choice, and that changes not yet in Drive that are on this Mac are kept — never "whichever
/// option, every unsynced change survives".
public enum RemoveAccountCopy {
    public static func title(email: String) -> String { "Remove \(email)?" }
    public static let body =
        "This removes the location from your Finder sidebar and stops syncing."

    public static let keepFilesOption = "Keep downloaded files on this Mac"
    public static let keepFilesHint =
        "Downloaded copies stay in a normal folder you can open. They stop updating."

    /// The label stays as the mock wrote it. It does **not** become "remove everything", and
    /// `.removeAll` is not used on this path: its header comment is "Don't keep any files that
    /// are current in the domain", which is the opposite of the guarantee below.
    public static let removeFilesOption = "Remove downloaded files too"
    public static let removeFilesHint =
        "Frees the space used by downloaded copies. Files with changes that haven't reached Drive are kept in a folder on this Mac."

    /// R18 — the guarantee, without a count nobody can compute yet.
    public static let unsyncedGuarantee =
        "Anything not yet uploaded is kept, whichever option you choose."

    public static let cancelButton = "Cancel"
    public static let confirmButton = "Remove"

    /// R17 — shown only when the removal returned a URL. `preservedLocation` is
    /// `_Nullable_result` in the header, so `nil` is a normal outcome and not a failure, and a
    /// "Reveal in Finder" pointing at a guessed path would be worse than no affordance.
    public static let revealPreservedButton = "Reveal kept files in Finder"
    public static func removedConfirmation(email: String) -> String {
        "\(email) is no longer in your Finder sidebar."
    }
}

/// R12 — the removal dialog. Two options, keep-files as the default.
///
/// It is a dialog rather than a checkbox in settings because macOS genuinely lets us remove a
/// location while keeping what is downloaded, and that is a real choice with real consequences.
public struct RemoveAccountDialog: View {
    private let email: String
    private let onCancel: () -> Void
    private let onRemove: (DomainRemovalMode) -> Void

    @State private var mode: DomainRemovalMode = .preserveDownloadedUserData

    public init(
        email: String,
        onCancel: @escaping () -> Void,
        onRemove: @escaping (DomainRemovalMode) -> Void
    ) {
        self.email = email
        self.onCancel = onCancel
        self.onRemove = onRemove
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(RemoveAccountCopy.title(email: email))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(AuthPalette.ink)
                Text(RemoveAccountCopy.body)
                    .font(.system(size: 13))
                    .foregroundStyle(AuthPalette.muted)
            }

            VStack(alignment: .leading, spacing: 10) {
                option(
                    .preserveDownloadedUserData,
                    title: RemoveAccountCopy.keepFilesOption,
                    hint: RemoveAccountCopy.keepFilesHint
                )
                option(
                    .preserveDirtyUserData,
                    title: RemoveAccountCopy.removeFilesOption,
                    hint: RemoveAccountCopy.removeFilesHint
                )
            }

            Text(RemoveAccountCopy.unsyncedGuarantee)
                .font(.system(size: 12))
                .foregroundStyle(AuthPalette.muted)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Spacer()
                Button(RemoveAccountCopy.cancelButton, action: onCancel)
                    .buttonStyle(QuietButtonStyle())
                Button(RemoveAccountCopy.confirmButton) { onRemove(mode) }
                    .buttonStyle(LampButtonStyle())
            }
        }
        .padding(24)
        .frame(width: 460, alignment: .leading)
        .background(AuthPalette.panel)
    }

    private func option(
        _ value: DomainRemovalMode,
        title: String,
        hint: String
    ) -> some View {
        Button {
            mode = value
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: mode == value ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(mode == value ? AuthPalette.lamp : AuthPalette.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundStyle(AuthPalette.ink)
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(AuthPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(mode == value ? [.isSelected] : [])
    }
}

/// R17 — the post-removal confirmation's "Reveal in Finder", on **both** removal paths.
///
/// Rendered only when the URL is non-`nil`, which is the whole of its logic: a UI that assumed a
/// URL would present a dead affordance, and the regression would be invisible until a user
/// removed an account with nothing materialized.
public struct PreservedLocationRow: View {
    private let email: String
    private let preservedLocation: URL?
    private let onReveal: (URL) -> Void

    public init(email: String, preservedLocation: URL?, onReveal: @escaping (URL) -> Void) {
        self.email = email
        self.preservedLocation = preservedLocation
        self.onReveal = onReveal
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(RemoveAccountCopy.removedConfirmation(email: email))
                .font(.system(size: 13))
                .foregroundStyle(AuthPalette.ink)
            if let preservedLocation {
                Button(RemoveAccountCopy.revealPreservedButton) { onReveal(preservedLocation) }
                    .buttonStyle(QuietButtonStyle())
            }
        }
        .padding(20)
        .frame(width: 420, alignment: .leading)
        .background(AuthPalette.panel)
    }
}
