import Foundation

/// Why a Drive call failed, in the only distinction clause 17 cares about.
///
/// **The discriminator is the response body, not the status code.** No source in the corpus
/// documents which status Drive returns for a stale `changes.list` page token, so the classifier
/// refuses to guess from the status alone: a token is discarded *only* when a `400` or `404`
/// arrives whose error body names the page token. Everything else — `401`, `403`, `408`, `429`,
/// every `5xx`, a `400` or `404` whose body says something else, and every transport-level
/// failure — is transient, retries under clause 23, and leaves the stored token byte-identical.
///
/// The asymmetry is deliberate and expensive in one direction only. Discarding a token on a
/// network blip costs a full re-enumeration of a 100,000-item Drive *and* makes the system drop
/// its own cache (`NSFileProviderEnumerating.h`: "we will drop all cached data and start the
/// enumeration over starting with sync anchor nil"). Keeping a genuinely dead token costs one
/// more failed call, after which the next tick tries again.
public enum DriveFailure: Error, Equatable, CustomStringConvertible {
    /// Clause 17's one discard path.
    case pageTokenRejected(status: Int, detail: String)
    /// Retry under clause 23's backoff, and leave every stored token alone.
    case rateLimited(status: Int, detail: String)
    case transient(status: Int?, detail: String)
    /// The account needs re-authorisation. Not a token problem and not retryable here; SCR-0002
    /// owns the repair, and this feature stops rather than looping on it.
    case authorizationFailed(status: Int, detail: String)

    public var isTransient: Bool {
        switch self {
        case .rateLimited, .transient: return true
        case .pageTokenRejected, .authorizationFailed: return false
        }
    }

    public var description: String {
        switch self {
        case let .pageTokenRejected(status, detail):
            return "Drive rejected the page token (HTTP \(status)): \(detail)"
        case let .rateLimited(status, detail):
            return "Drive rate limited (HTTP \(status)): \(detail)"
        case let .transient(status, detail):
            return "transient Drive failure (\(status.map(String.init) ?? "no response")): \(detail)"
        case let .authorizationFailed(status, detail):
            return "Drive authorization failed (HTTP \(status)): \(detail)"
        }
    }
}

public enum DriveErrorClassifier {
    /// The strings a Drive error body uses when the page token is the problem. Matched
    /// case-insensitively against the parsed error's `message`, `location` and `reason` fields.
    ///
    /// `pagetoken` is Drive's own `location` value; `page token` covers the prose form some error
    /// messages use. Both are checked because the API reference documents neither.
    static let pageTokenMarkers = ["pagetoken", "page token"]

    /// The `reason` values Google documents for rate limiting. `403` alone is not enough — a `403`
    /// is also how Drive reports a permission failure, which is not something to back off on.
    static let rateLimitReasons: Set<String> = [
        "userratelimitexceeded", "ratelimitexceeded", "quotaexceeded",
        "dailylimitexceeded", "sharingratelimitexceeded",
    ]

    public static func classify(status: Int, body: Data) -> DriveFailure {
        let detail = Self.detail(from: body)
        let fields = Self.errorFields(from: body)

        switch status {
        case 400, 404:
            // Clause 17's discriminator. The *body*, never the status.
            if Self.namesPageToken(fields) {
                return .pageTokenRejected(status: status, detail: detail)
            }
            return .transient(status: status, detail: detail)
        case 401:
            return .authorizationFailed(status: status, detail: detail)
        case 403:
            // A rate-limit `403` and a permission `403` are the same status and opposite
            // responses: one backs off, the other must not. The reason field is what separates
            // them, so a `403` with no recognised reason is treated as transient — it retries and
            // touches nothing, which is the safe direction for both.
            if fields.reasons.contains(where: rateLimitReasons.contains) {
                return .rateLimited(status: status, detail: detail)
            }
            return .transient(status: status, detail: detail)
        case 429:
            return .rateLimited(status: status, detail: detail)
        default:
            return .transient(status: status, detail: detail)
        }
    }

    /// A failure with no HTTP response at all — a dropped connection, DNS, a timeout. Transient by
    /// construction: there is no body to name a token, so nothing can be discarded on it.
    public static func classify(transportError: Error) -> DriveFailure {
        .transient(status: nil, detail: String(describing: transportError))
    }

    struct ErrorFields {
        var messages: [String] = []
        var locations: [String] = []
        var reasons: [String] = []
        /// The raw body, lowercased, for the case where the response is not the JSON error
        /// envelope at all (an HTML error page from a proxy, say).
        var raw: String = ""
    }

    static func namesPageToken(_ fields: ErrorFields) -> Bool {
        // Narrowest evidence first. Drive's own stale-token error carries
        // `"location": "pageToken"`, so when a `location` is present it is the answer and the
        // prose is not consulted — otherwise a *file* called `pageToken.txt` named in an
        // unrelated "File not found" message would discard a perfectly good token, and clause
        // 17's discard is the expensive direction (the system drops its whole cache).
        //
        // Only where the response carries no location at all does the message decide, and only
        // where it is not the JSON error envelope at all does the raw body.
        let haystack: [String]
        if !fields.locations.isEmpty {
            haystack = fields.locations
        } else if !fields.messages.isEmpty {
            haystack = fields.messages + fields.reasons
        } else {
            haystack = [fields.raw]
        }
        return haystack.contains { candidate in
            pageTokenMarkers.contains { candidate.contains($0) }
        }
    }

    static func errorFields(from body: Data) -> ErrorFields {
        var fields = ErrorFields()
        fields.raw = String(decoding: body, as: UTF8.self).lowercased()
        guard
            let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let error = root["error"] as? [String: Any]
        else { return fields }

        if let message = error["message"] as? String { fields.messages.append(message.lowercased()) }
        if let status = error["status"] as? String { fields.reasons.append(status.lowercased()) }
        for entry in (error["errors"] as? [[String: Any]]) ?? [] {
            if let message = entry["message"] as? String { fields.messages.append(message.lowercased()) }
            if let location = entry["location"] as? String { fields.locations.append(location.lowercased()) }
            if let reason = entry["reason"] as? String { fields.reasons.append(reason.lowercased()) }
        }
        return fields
    }

    static func detail(from body: Data) -> String {
        guard
            let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let error = root["error"] as? [String: Any],
            let message = error["message"] as? String
        else {
            let text = String(decoding: body, as: UTF8.self)
            return String(text.prefix(200))
        }
        return message
    }
}
