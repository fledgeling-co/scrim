import Foundation

/// Whether this build runs against an **unverified** Google Cloud project, and what follows from it.
///
/// Scrim requests the restricted `auth/drive` scope, which the product cannot be built without:
/// `drive.file` grants only files the app created or the user picked through Google's picker, and
/// neither describes mounting an existing Drive into Finder. Running that scope unverified is
/// explicitly allowed for personal and testing use, so no verification, brand review or security
/// assessment applies today (`docs/OAUTH-VERIFICATION.md`).
///
/// **One consequence reaches the product, and it is not cosmetic.** A Testing-status project is
/// issued a refresh token that expires after **7 days** — Google exempts only apps whose scopes are
/// a subset of name, email address and profile, which `auth/drive` is not. So sign-in lasts about a
/// week, and then the refresh fails terminally, the extension latches the account
/// `needsReauthorization` (SCR-0002 R22), and sync stops until a person signs in again.
///
/// That path is built and correct. What would be wrong is presenting it the way a genuine auth
/// failure is presented: "Scrim lost access to your Drive" reads as a fault, and a weekly expiry
/// nobody was told about reads as the product being broken. This flag exists so a surface can say
/// the true thing instead.
///
/// It is deliberately **not** a switch that disables features. Everything works under Testing
/// status, so gating features would remove working behaviour to no end; the honest difference is
/// what the user is told about how long a sign-in lasts.
public enum VerificationState: String, Sendable, CaseIterable {
    /// The default while this is a personal app. Consent shows an unverified-app warning, a cap
    /// applies to how many accounts may grant access, and refresh tokens last 7 days.
    case unverified

    /// Set once Google has approved the restricted scope. Refresh tokens then last until they are
    /// revoked or go unused, so a sign-in is expected to survive indefinitely.
    case verified

    /// Read from the build rather than hardcoded at the call site, so flipping it after approval is
    /// one edit and not a search. `Info.plist` wins where it names a value, which lets a signed
    /// build differ from a `swift test` run without a second code path.
    public static func current(
        bundle: [String: Any]? = Bundle.main.infoDictionary
    ) -> VerificationState {
        guard
            let raw = bundle?["ScrimOAuthVerificationState"] as? String,
            let state = VerificationState(rawValue: raw)
        else { return .unverified }
        return state
    }

    /// How long a sign-in can be expected to last, or nil where it is not bounded by verification.
    ///
    /// A `Duration` rather than a formatted string: the number belongs here, next to the reason for
    /// it, and how to say it belongs to whichever surface is saying it.
    public var refreshTokenLifetime: Duration? {
        switch self {
        case .unverified: return .seconds(7 * 24 * 60 * 60)
        case .verified: return nil
        }
    }

    /// Whether a terminal auth failure is **expected** rather than exceptional.
    ///
    /// The distinction a surface needs: under `unverified` the account will latch
    /// `needsReauthorization` roughly weekly by design, and copy that treats it as a fault is
    /// telling the user something untrue about their own setup.
    public var expectsPeriodicReauthorization: Bool { refreshTokenLifetime != nil }
}
