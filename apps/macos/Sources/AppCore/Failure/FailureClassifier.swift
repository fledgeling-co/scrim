import Foundation
import SyncStore

#if canImport(FileProvider)
    import FileProvider
#endif

/// Transport-level outcomes, coarse on purpose (clause 6).
///
/// Only a **reachability** failure is `offline`. A timeout is a slow server as often as an absent
/// network, and calling it offline would tell the user their connection is down while it is not.
public enum TransportFailure: Equatable, Hashable, Sendable {
    /// No route, no DNS, connection refused, connection lost — the network is not there.
    case unreachable
    case timedOut
    case other

    /// The `URLError` codes that genuinely mean "the network is not there".
    public init(urlError code: URLError.Code) {
        switch code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
            .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff,
            .dataNotAllowed, .callIsActive:
            self = .unreachable
        case .timedOut:
            self = .timedOut
        default:
            self = .other
        }
    }
}

/// A materialized-set shrink, already attributed (clause 5, A4).
///
/// `unattributedItemCount` is the residual **after** subtracting every delta explained by a
/// recorded local operation — an `evictItem` run (SCR-0016), an unpin, or a delete. A shrink with
/// no residual is not a failure at all, and the classifier says so rather than inventing one.
public struct EvictionObservation: Equatable, Hashable, Sendable {
    public let unattributedItemCount: Int
    public let unattributedBytes: Int64

    public init(unattributedItemCount: Int, unattributedBytes: Int64) {
        self.unattributedItemCount = unattributedItemCount
        self.unattributedBytes = unattributedBytes
    }
}

/// Everything a failure can arrive as, in one value.
///
/// The classifier is a function of exactly this — `(Drive status, Drive error body, transport
/// error, local errno)` plus the two inputs clauses 7 and 8 name and the cached quota clause 4's
/// fallback needs. **No call site classifies inline**: every path that can fail builds one of
/// these and hands it here.
public struct FailureInput: Equatable, Sendable {
    /// A code in `NSFileProviderErrorDomain`. Only that domain; a `-1002` in some other domain is
    /// a different error entirely.
    public var providerErrorCode: Int?
    /// The HTTP status of a Drive response.
    public var driveStatus: Int?
    /// The machine-readable `reason` parsed out of a Drive error body (clause 4).
    public var driveErrorReason: String?
    /// The OAuth token endpoint's `error` code, when the failure came from there.
    public var oauthErrorCode: String?
    public var transport: TransportFailure?
    public var localErrno: Int32?
    /// Clause 8 — the domain was deliberately paused. Pause is a state, not a failure.
    public var domainIsDisconnected: Bool
    public var eviction: EvictionObservation?
    /// Clause 21 — the cached `about.get` `storageQuota`. Read from the cache, never fetched per
    /// classification.
    public var cachedQuota: DriveQuotaSnapshot?

    public init(
        providerErrorCode: Int? = nil,
        driveStatus: Int? = nil,
        driveErrorReason: String? = nil,
        oauthErrorCode: String? = nil,
        transport: TransportFailure? = nil,
        localErrno: Int32? = nil,
        domainIsDisconnected: Bool = false,
        eviction: EvictionObservation? = nil,
        cachedQuota: DriveQuotaSnapshot? = nil
    ) {
        self.providerErrorCode = providerErrorCode
        self.driveStatus = driveStatus
        self.driveErrorReason = driveErrorReason
        self.oauthErrorCode = oauthErrorCode
        self.transport = transport
        self.localErrno = localErrno
        self.domainIsDisconnected = domainIsDisconnected
        self.eviction = eviction
        self.cachedQuota = cachedQuota
    }
}

extension FailureInput {
    public static func providerError(_ code: Int) -> FailureInput {
        FailureInput(providerErrorCode: code)
    }

    /// A Drive response, with its body parsed for the `reason` clause 4 discriminates on.
    public static func drive(
        status: Int,
        body: Data? = nil,
        quota: DriveQuotaSnapshot? = nil
    ) -> FailureInput {
        FailureInput(
            driveStatus: status,
            driveErrorReason: body.flatMap(DriveErrorBody.reason(in:)),
            cachedQuota: quota
        )
    }

    public static func transport(_ failure: TransportFailure) -> FailureInput {
        FailureInput(transport: failure)
    }

    public static func errno(_ code: Int32) -> FailureInput {
        FailureInput(localErrno: code)
    }

    public static let disconnectedDomain = FailureInput(domainIsDisconnected: true)

    public static func eviction(_ observation: EvictionObservation) -> FailureInput {
        FailureInput(eviction: observation)
    }
}

/// Drive's error payload, in both shapes it ships in.
///
/// The classic body is `{"error":{"errors":[{"reason":"userRateLimitExceeded", …}]}}`; the newer
/// one carries `details` instead. Both are read, because a classifier that understands one shape
/// silently falls through to the ambiguous 403 path on the other.
public enum DriveErrorBody {
    public static func reason(in data: Data) -> String? {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = root["error"] as? [String: Any]
        else { return nil }

        if let errors = error["errors"] as? [[String: Any]],
            let reason = errors.compactMap({ $0["reason"] as? String }).first {
            return reason
        }
        if let details = error["details"] as? [[String: Any]],
            let reason = details.compactMap({ $0["reason"] as? String }).first {
            return reason
        }
        return error["status"] as? String
    }
}

/// The single pure classifier (clause 1). **The table is the deliverable.**
///
/// | Input | Cause | Fault? |
/// |---|---|---|
/// | `notAuthenticated` (-1000), Drive `401`, `invalid_grant` / `invalid_client` /
///   `unauthorized_client` | `signedOut` | yes |
/// | `insufficientQuota` (-1003), Drive `403` + a storage reason | `driveFull` | yes |
/// | Drive `429`, Drive `403` + a rate-limit reason | `rateLimited` | no |
/// | Local `ENOSPC` | `localDiskPressure(.writeFailed)` | yes |
/// | Unattributed materialized-set shrink | `localDiskPressure(.automaticEviction)` | no |
/// | `serverUnreachable` (-1004), transport reachability failure | `offline` | no |
/// | `-1002`, a disconnected domain, a fully attributed shrink | `none` | — |
/// | anything else | `other` | no |
public enum FailureClassifier {
    // The four framework codes, taken from the SDK's own constants rather than from literals, so a
    // value that ever moves is a build failure instead of a silent misclassification. Verified
    // against the shipping SDK: `NSFileProviderError.h` gives -1000, -1002, -1003, -1004, and
    // `pageExpired` is defined as `= NSFileProviderErrorSyncAnchorExpired` — one raw value under
    // two names, which is why clause 7 is asserted on the value.
    #if canImport(FileProvider)
        public static let notAuthenticatedCode = NSFileProviderError.Code.notAuthenticated.rawValue
        public static let syncAnchorExpiredCode = NSFileProviderError.Code.syncAnchorExpired.rawValue
        public static let insufficientQuotaCode = NSFileProviderError.Code.insufficientQuota.rawValue
        public static let serverUnreachableCode = NSFileProviderError.Code.serverUnreachable.rawValue
    #else
        public static let notAuthenticatedCode = -1000
        public static let syncAnchorExpiredCode = -1002
        public static let insufficientQuotaCode = -1003
        public static let serverUnreachableCode = -1004
    #endif

    /// The rate-limit reasons the corpus actually cites (`openai-gpt56.md` § backoff, against
    /// Google's usage-limits page).
    public static let rateLimitReasons: Set<String> = [
        "ratelimitexceeded",
        "userratelimitexceeded",
    ]

    /// The storage-exhaustion reason. **Unverified against a live response** (spec Q1): no reason
    /// string for storage exhaustion appears anywhere in `docs/deep-research/`, and this value is
    /// carried from `spec-SCR-0007.md` R19, itself uncited. Clause 4's cached-quota fallback is
    /// what actually covers the storage side, and it is what the gating test asserts.
    public static let storageExhaustionReasons: Set<String> = [
        "storagequotaexceeded"
    ]

    /// The token-endpoint codes that mean the refresh token is gone for good.
    public static let terminalOAuthCodes: Set<String> = [
        "invalid_grant",
        "invalid_client",
        "unauthorized_client",
    ]

    /// Total over every input: exactly one cause, or the explicit non-condition.
    public static func classify(_ input: FailureInput) -> Classification {
        // Clause 8 first. A paused domain's failures are not the user's problem to see.
        if input.domainIsDisconnected { return .none(.domainDisconnected) }

        if let code = input.providerErrorCode {
            switch code {
            // Clause 7 — recovery, not a cause. Asserted on the value, since `syncAnchorExpired`
            // and `pageExpired` are the same one and cannot be told apart by name.
            case syncAnchorExpiredCode: return .none(.syncAnchorExpired)
            case notAuthenticatedCode: return .cause(.signedOut)
            case insufficientQuotaCode: return .cause(.driveFull)
            case serverUnreachableCode: return .cause(.offline)
            default: break  // Some other provider error; the remaining signals may still name it.
            }
        }

        if let code = input.oauthErrorCode?.lowercased(), terminalOAuthCodes.contains(code) {
            return .cause(.signedOut)
        }

        if let status = input.driveStatus {
            switch status {
            case 401: return .cause(.signedOut)
            case 429: return .cause(.rateLimited)
            case 403: return classify403(input)
            default: break
            }
        }

        if let transport = input.transport, transport == .unreachable {
            return .cause(.offline)
        }

        // Clause 5 — a Drive quota condition can never reach here, because it arrives on a
        // different field entirely.
        if input.localErrno == ENOSPC { return .cause(.localDiskPressure(.writeFailed)) }

        if let eviction = input.eviction {
            // A shrink fully explained by a recorded local run is not a failure at all.
            return eviction.unattributedItemCount > 0
                ? .cause(.localDiskPressure(.automaticEviction))
                : .none(.attributedLocalOperation)
        }

        return .cause(.other)
    }

    /// A convenience over `NSError` for call sites holding one. Anything outside
    /// `NSFileProviderErrorDomain` classifies on its transport reading, so a `URLError` still
    /// reaches `offline`.
    public static func classify(
        error: Error,
        quota: DriveQuotaSnapshot? = nil,
        domainIsDisconnected: Bool = false
    ) -> Classification {
        let nsError = error as NSError
        var input = FailureInput(
            domainIsDisconnected: domainIsDisconnected,
            cachedQuota: quota
        )
        if nsError.domain == NSFileProviderErrorDomain {
            input.providerErrorCode = nsError.code
        } else if let urlError = error as? URLError {
            input.transport = TransportFailure(urlError: urlError.code)
        } else if nsError.domain == NSURLErrorDomain {
            input.transport = TransportFailure(urlError: URLError.Code(rawValue: nsError.code))
        } else if nsError.domain == NSPOSIXErrorDomain {
            input.localErrno = Int32(nsError.code)
        }
        return classify(input)
    }

    /// Clauses 3 and 4 share HTTP 403, which is risk R1 — the highest-consequence classification
    /// bug in the feature. Misrouting rate limiting to `driveFull` sends a user to buy Google
    /// storage they do not need; misrouting the reverse hides a real blockage behind "this is
    /// normal". So this discriminates on the `reason` field and, where that is absent or
    /// unrecognised, on the cached `storageQuota` — and **never** on the status code.
    private static func classify403(_ input: FailureInput) -> Classification {
        if let reason = input.driveErrorReason?.lowercased() {
            if rateLimitReasons.contains(reason) { return .cause(.rateLimited) }
            if storageExhaustionReasons.contains(reason) { return .cause(.driveFull) }
        }

        guard let quota = input.cachedQuota else {
            // No reason and no cached quota. Choosing either side here would be exactly the
            // "default on the status code" clause 4 forbids, so the honest answer is the neutral
            // catch-all: it presents as normal operation and never sends anyone to buy storage.
            return .cause(.other)
        }
        guard let limit = quota.limitBytes else {
            // Drive omits `limit` for an unlimited pooled quota, so there is no storage ceiling to
            // be at.
            return .cause(.rateLimited)
        }
        return quota.usageBytes >= limit ? .cause(.driveFull) : .cause(.rateLimited)
    }
}

#if !canImport(FileProvider)
    private let NSFileProviderErrorDomain = "NSFileProviderErrorDomain"
#endif
