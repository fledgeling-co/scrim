import AppCore
import SwiftUI

/// Spec R26 — the copy `onboarding-connect.html` carries, verbatim. Held as constants so the
/// screen and its test read the same strings and a rewrite is a visible diff.
public enum ConnectAccountCopy {
    public static let waitingBadge = "waiting for the browser"
    public static let waitingTitle = "Finish signing in your browser"
    public static let waitingBody =
        "Google only allows sign-in in a real browser, so Scrim never sees your password."
    public static let reopenButton = "Open the page again"
    public static let cancelButton = "Cancel"

    public static let failureTitle = "Sign-in didn't complete"
    public static let failureBody =
        "The browser closed before Google sent us back. Nothing was changed — try again."

    /// Spec R2 — a build with no client id says what to do about it rather than failing
    /// generically.
    public static let notConfiguredTitle = "Sign-in isn't configured in this build"
}

/// Spec R26 — the hand-off screen.
public struct ConnectAccountView: View {
    private let phase: SignInPhase
    private let notConfiguredRemedy: String?
    private let onOpenAgain: () -> Void
    private let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        phase: SignInPhase,
        notConfiguredRemedy: String? = nil,
        onOpenAgain: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.phase = phase
        self.notConfiguredRemedy = notConfiguredRemedy
        self.onOpenAgain = onOpenAgain
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            statusBadge
            Text(title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(AuthPalette.ink)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(AuthPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(ConnectAccountCopy.reopenButton, action: onOpenAgain)
                    .buttonStyle(LampButtonStyle())
                Button(ConnectAccountCopy.cancelButton, action: onCancel)
                    .buttonStyle(QuietButtonStyle())
            }
            .padding(.top, 4)
        }
        .padding(28)
        .frame(width: 420, alignment: .leading)
        .background(AuthPalette.panel)
    }

    @ViewBuilder
    private var statusBadge: some View {
        if case .waitingForBrowser = phase {
            HStack(spacing: 8) {
                // Static first: the pulse only runs where the user has not asked for less
                // motion.
                Circle()
                    .fill(AuthPalette.lamp)
                    .frame(width: 7, height: 7)
                    .opacity(reduceMotion ? 1 : 0.9)
                Text(ConnectAccountCopy.waitingBadge)
                    // Mono for state values (DESIGN.md § Type).
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AuthPalette.muted)
            }
        }
    }

    private var title: String {
        switch phase {
        case .failed(.notConfigured): return ConnectAccountCopy.notConfiguredTitle
        case .failed: return ConnectAccountCopy.failureTitle
        default: return ConnectAccountCopy.waitingTitle
        }
    }

    private var message: String {
        switch phase {
        case .failed(.notConfigured): return notConfiguredRemedy ?? ClientID.remedy
        case .failed: return ConnectAccountCopy.failureBody
        default: return ConnectAccountCopy.waitingBody
        }
    }
}
