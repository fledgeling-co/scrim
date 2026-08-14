import CryptoKit
import Foundation

/// R5–R8 — the boundary every value crosses on its way into a diagnostics bundle.
///
/// **This type is built first and everything else is assembly**, because it decides the whole of
/// what the bundle can leak. The feature's promise is that a user can attach the file to an email
/// without reading it, and that promise is exactly this file being right.
///
/// Three separate mechanisms, because they fail in different places:
///
/// - **Structured fields are default-excluded** (R8). A key reaches the bundle only if it is on
///   `allowedFieldKeys`, so a field added to a log call or a domain property next month is absent
///   until someone puts it on the list. The opposite arrangement — a denylist of key names, which
///   is what `CP §4`'s Pino `redact` allowlist actually is — includes new fields by default, and
///   the one that leaks is always the one nobody thought to list.
/// - **Free text is scanned, and a matching line is dropped whole** (R8). A field allowlist cannot
///   see inside a message string: a token interpolated into `"refreshing with \(token)"` is a
///   value, not a field. Partial masking is not offered, because a masked line still tells the
///   reader the shape and length of what was there and a mask that mis-anchors leaves a suffix.
/// - **Every value registered with `SecretVault` is removed by exact match**, which is what
///   catches a credential whose shape nobody enumerated. The shape patterns are the weaker
///   instrument and the spec's Risks say so; the vault is what makes the pair usable.
///
/// Names are hashed rather than dropped (R7) so that occurrences of one name correlate *within* a
/// bundle — which is what makes a support conversation possible — and not across bundles, because
/// the salt is fresh per bundle and is never written into it.
public struct Redaction: Sendable {
    /// R7 — 32 random bytes, generated per bundle and never serialised. Two collections of an
    /// unchanged domain therefore produce different hashes for the same name (AC6), so a name
    /// cannot be recovered by building a rainbow table once and reusing it against every bundle
    /// a user ever sends.
    private let salt: Data
    private let vault: SecretVault

    public init(salt: Data = Redaction.freshSalt(), vault: SecretVault = .shared) {
        self.salt = salt
        self.vault = vault
    }

    /// `SystemRandomNumberGenerator` is documented as suitable for cryptographic use on Apple
    /// platforms; it is the same source `SecRandomCopyBytes` draws from.
    public static func freshSalt() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: UInt8.min...UInt8.max, using: &generator) })
    }

    // MARK: - R7 — names

    /// `name-<hex>`, `<hex>` being the first 8 bytes of `SHA-256(salt ‖ name)`.
    ///
    /// Sixteen hex characters, which is what AC5's `name-[0-9a-f]{16}` matches. Eight bytes is
    /// ample against collision within one bundle's name set and short enough to stay readable in
    /// a log line a human is scanning.
    public func hashedName(_ name: String) -> String {
        var input = salt
        input.append(contentsOf: Array(name.utf8))
        let digest = SHA256.hash(data: input)
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "name-\(hex)"
    }

    /// Replaces every path component of a file path with its hash, keeping the separators so the
    /// depth of the tree — which is diagnostic — survives.
    public func hashedPath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? "" : hashedName(String($0)) }
            .joined(separator: "/")
    }

    // MARK: - R8 — structured fields

    /// The complete set of field keys that may appear in a bundle.
    ///
    /// Adding a key here is the deliberate act R8 asks for. Every key on it is a fact about
    /// Scrim, macOS or the *shape* of the user's Drive — never a fact about the content of a file
    /// and never anything derived from a credential. `fileId` is present on purpose (A5): Drive
    /// file ids are opaque and are the only way to correlate a bundle against Drive during
    /// support.
    public static let allowedFieldKeys: Set<String> = [
        // Identity of the run.
        "schemaVersion", "collectedAt", "appVersion", "appBuild", "extensionVersion",
        "extensionBuild", "osVersion",
        // Domain facts (R3).
        "domainIdentifier", "displayName", "isDisconnected", "userEnabled", "hidden",
        "replicated", "hasAccountRow",
        // Counts (R3).
        "itemsEnumerated", "pinnedRoots", "pendingItems", "erroredItems", "errorCode",
        "errorClass", "isFault", "occurrenceCount",
        // Checklist rows (R3, consumed from SCR-0018).
        "rowTitle", "rowState", "rowDetail",
        // Anchors and transfers.
        "scope", "anchorIsValid", "anchorObtainedAt", "direction", "transferState",
        "bytesTransferred", "totalBytes",
        // The verbose-logging window (R13–R15).
        "verboseLoggingEnabled", "verboseLoggingExpiresAt",
        // Log entries.
        "subsystem", "category", "level", "timestamp", "message",
        // A5 — opaque and needed for correlation.
        "fileId",
        // A1 — the truncation record.
        "truncated", "truncatedEntries", "byteSize", "fileName",
        // SCR-0016 clause 20 — the eviction runs. Every one is a fact about Scrim's own work or
        // about the *shape* of what it could not remove, never about a file's content. The
        // blocker names are hashed before they get here (R7); the reason codes are ours and are
        // the diagnostic value — "eleven items, all openElsewhere" is a support answer where
        // "eleven items" is not.
        "runId", "trigger", "bytesConsidered", "bytesFreed", "itemsEvicted", "itemsExamined",
        "passCount", "terminationReason", "startedAt", "completedAt", "blockerReason",
        "blockerCount",
    ]

    /// R8 — drops every pair whose key is not on the allowlist, and scans the value of every pair
    /// that survives. A field that is allowed by key but whose *value* carries a token shape is
    /// still removed: the allowlist decides which questions may be answered, not that any answer
    /// is safe.
    public func allowedFields(_ fields: [String: String]) -> [String: String] {
        var kept: [String: String] = [:]
        for (key, value) in fields where Self.allowedFieldKeys.contains(key) {
            guard let scanned = scannedText(value) else { continue }
            kept[key] = scanned
        }
        return kept
    }

    // MARK: - R8 — free text

    /// Returns the text with every registered secret removed, or `nil` when the line carries a
    /// token *shape* and must be dropped whole.
    ///
    /// The order is deliberate: the vault runs first, so a registered credential is replaced by a
    /// placeholder and the surrounding line survives — a line that says "refreshing the token for
    /// account A" is useful and now carries nothing. The shape scan runs on what is left, so it
    /// fires only on material the vault did not know about, which is the case it exists for.
    public func scannedText(_ text: String) -> String? {
        let scrubbed = vault.redact(text)
        if Self.carriesTokenShape(scrubbed) { return nil }
        return scrubbed
    }

    /// The four shapes R8 names.
    ///
    /// The last one — any base64url run of 40 or more characters — is the broad net, and it is
    /// deliberately broader than "a token". Dropping a log line that merely contained a long
    /// opaque identifier costs one line of a diagnostics file; keeping one that contained a
    /// bearer credential costs the user their Drive.
    public static func carriesTokenShape(_ text: String) -> Bool {
        for pattern in tokenShapePatterns {
            let range = NSRange(text.startIndex..., in: text)
            if pattern.firstMatch(in: text, range: range) != nil { return true }
        }
        return false
    }

    private static let tokenShapePatterns: [NSRegularExpression] = {
        let sources = [
            // Google access tokens.
            #"ya29\.\S"#,
            // Google refresh tokens.
            #"1//\S"#,
            // Any `Authorization: Bearer …` value, however the header was spelled.
            #"[Bb]earer\s+\S"#,
            // A long opaque run: base64, base64url, or hex of credential length.
            #"[A-Za-z0-9_-]{40,}"#,
        ]
        return sources.compactMap { try? NSRegularExpression(pattern: $0) }
    }()
}
