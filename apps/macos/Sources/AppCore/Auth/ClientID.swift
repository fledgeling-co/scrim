import Foundation

/// Spec R2 — the client id is a build-time value read from the bundle. Absent, left as an
/// unsubstituted build variable, or not a Google client id at all are all *the same named
/// state* with a remedy, never a generic sign-in failure.
public enum ClientID {
    public static let infoPlistKey = "SCRIMGoogleClientID"
    public static let infoPlistSecretKey = "SCRIMGoogleClientSecret"
    public static let suffix = ".apps.googleusercontent.com"

    public static let remedy = """
        Set SCRIM_GOOGLE_CLIENT_ID in the build environment (it is injected into \
        Info.plist as \(infoPlistKey) by project.yml), then rebuild.
        """

    public static func validate(_ raw: String?) -> Result<String, AuthError> {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return .failure(.notConfigured(remedy: remedy)) }
        // An unsubstituted `$(SCRIM_GOOGLE_CLIENT_ID)` reaches the plist verbatim when the
        // variable is unset, and reads as a perfectly good string to everything else.
        guard !trimmed.contains("$("), !trimmed.hasPrefix("${") else {
            return .failure(.notConfigured(remedy: remedy))
        }
        guard trimmed.hasSuffix(suffix), trimmed.count > suffix.count else {
            return .failure(.notConfigured(remedy: remedy))
        }
        return .success(trimmed)
    }

    public static func secretFromBundle(_ bundle: Bundle = .main) -> String? {
        guard let raw = bundle.object(forInfoDictionaryKey: infoPlistSecretKey) as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$("), !trimmed.hasPrefix("${") else {
            return nil
        }
        return trimmed
    }

    /// Reads and validates the id the app was built with.
    public static func fromBundle(_ bundle: Bundle = .main) -> Result<String, AuthError> {
        validate(bundle.object(forInfoDictionaryKey: infoPlistKey) as? String)
    }
}
