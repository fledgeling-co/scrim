#if canImport(FileProvider)
    import FileProvider
    import Foundation

    /// What a Drive write failed with, before anything has decided what to tell the system.
    ///
    /// Kept as data rather than as an `Error` so the row can persist it unclassified: no published
    /// Drive error describes the 750 GB/day upload cap, so the only way that failure class ever
    /// becomes distinguishable is if a real rejection is stored verbatim and classified later
    /// (R20, and SCR-0018 A7 owns the classification).
    public struct DriveWriteFailure: Error, Equatable, Sendable {
        public var status: Int?
        /// Drive's own `reason` / `status` string from the error envelope, lowercased.
        public var reason: String?
        public var message: String
        /// The first 512 bytes of the body, for a failure nobody has a classifier for yet.
        public var bodySnippet: String?
        /// True when there was no HTTP response at all — DNS, a dropped connection, a timeout.
        public var isTransportFailure: Bool

        public init(
            status: Int? = nil,
            reason: String? = nil,
            message: String = "",
            bodySnippet: String? = nil,
            isTransportFailure: Bool = false
        ) {
            self.status = status
            self.reason = reason
            self.message = message
            self.bodySnippet = bodySnippet
            self.isTransportFailure = isTransportFailure
        }

        /// The `reason` values Google documents for rate limiting, reused from SCR-0005's
        /// classifier rather than re-listed: a `403` is also how Drive reports a permission
        /// failure, and the two take opposite actions.
        public var isRateLimited: Bool {
            if status == 429 { return true }
            guard status == 403, let reason else { return false }
            return DriveErrorClassifier.rateLimitReasons.contains(reason)
        }

        public var isQuotaExceeded: Bool {
            reason == "storagequotaexceeded"
        }

        public var isPermissionRefused: Bool {
            status == 403 && reason == "insufficientfilepermissions"
        }

        public static func parse(status: Int, body: Data) -> DriveWriteFailure {
            let fields = DriveErrorClassifier.errorFields(from: body)
            return DriveWriteFailure(
                status: status,
                reason: fields.reasons.first,
                message: DriveErrorClassifier.detail(from: body),
                bodySnippet: String(String(decoding: body, as: UTF8.self).prefix(512)),
                isTransportFailure: false
            )
        }
    }

    /// Which callback the error is being returned from. `deleteItem` is the only one whose
    /// completion carries no item, and the only one with a rejection code of its own.
    public enum WriteOperationKind: Sendable, Equatable {
        case create
        case modify
        case delete
    }

    /// R19 — Drive's failures to the closed set of errors these callbacks may return.
    ///
    /// **The set really is closed.** `NSFileProviderReplicatedExtension.h` lists the domains it
    /// accepts and says anything else is reconstructed by the system as `NSCocoaErrorDomain` /
    /// `NSXPCConnectionReplyInvalid` — so returning a raw `NSURLError`, which is in neither domain,
    /// produces unspecified behaviour rather than the retry an earlier draft assumed. Unmapped
    /// failures are therefore wrapped into that code deliberately, with the original under
    /// `NSUnderlyingErrorKey`, which is the rule SCR-0006 clause 9 adopted for the fetch path.
    ///
    /// Two codes are named here only to be refused, because both are reachable-looking and both
    /// destroy something:
    ///
    /// - `excludedFromSync` has the system download the item and every descendant and then issue
    ///   `deleteItem` for it — which clause 18 maps to `files.delete`. On a Google Doc the user
    ///   merely edited, that permanently removes the document.
    /// - `notAuthenticated` is "the user credentials cannot be verified", and the system responds
    ///   by backing off "until the next time it is signalled" — one save on a Workspace file would
    ///   tell a signed-in user they are signed out and stall every other modification in the
    ///   domain. It is legitimate *only* after a refresh has actually failed (Assumption 4).
    public enum WriteErrorMapper {
        /// Codes this path must never return for a write it simply could not perform. Held as a
        /// list so the guard is one value a test can read, rather than a rule in a comment.
        public static let destructiveCodes: [NSFileProviderError.Code] = [
            .excludedFromSync,
            .cannotSynchronize,
            .noSuchItem,
        ]

        public static func error(
            for failure: DriveWriteFailure,
            operation: WriteOperationKind,
            item: NSFileProviderItem? = nil,
            credentialsRefreshFailed: Bool = false
        ) -> NSError {
            // A transport failure never reached Drive, so there is no status to read and nothing
            // about the account to conclude.
            if failure.isTransportFailure {
                return fileProviderError(.serverUnreachable, failure: failure)
            }
            if failure.isQuotaExceeded {
                return fileProviderError(.insufficientQuota, failure: failure)
            }
            if failure.status == 401 {
                // Assumption 4: a 401 is "refresh, then retry once". Only a refresh that itself
                // failed is the user's problem, and only then may the sign-in sheet be provoked.
                guard credentialsRefreshFailed else {
                    return unspecified(failure: failure)
                }
                return fileProviderError(.notAuthenticated, failure: failure)
            }
            if operation == .delete, failure.isPermissionRefused, let item {
                // The header: this causes the system to re-create the item on disk, which is the
                // honest outcome — the file still exists on Drive and Finder should show it again
                // rather than pretending the delete worked.
                let rejection = NSError.fileProviderErrorForRejectedDeletion(of: item) as NSError
                return annotate(rejection, failure: failure)
            }
            return unspecified(failure: failure)
        }

        /// The non-empty directory rejection (clause 18). Not derived from a Drive response —
        /// nothing is sent — so it has its own entry point.
        public static func directoryNotEmpty() -> NSError {
            NSError(
                domain: NSFileProviderErrorDomain,
                code: NSFileProviderError.directoryNotEmpty.rawValue,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "This folder still has items in it. Deleting it would delete everything inside."
                ]
            )
        }

        /// R25 — a file Drive will refuse on size. Reported before a byte moves, so it is ours
        /// rather than Drive's.
        public static func overSizeLimit(totalBytes: Int64) -> NSError {
            NSError(
                domain: NSFileProviderErrorDomain,
                code: NSFileProviderError.insufficientQuota.rawValue,
                userInfo: [
                    NSLocalizedDescriptionKey: DriveUploadLimits.overLimitReason(
                        totalBytes: totalBytes
                    )
                ]
            )
        }

        /// R22 — the cancellation the header names. `NSUserCancelledError` is in
        /// `NSCocoaErrorDomain`, which is inside the closed set.
        public static func cancelled() -> NSError {
            NSError(
                domain: NSCocoaErrorDomain,
                code: NSUserCancelledError,
                userInfo: [NSLocalizedDescriptionKey: "The transfer was cancelled."]
            )
        }

        /// SCR-0017 clause 8's failure path — the conflict copy did not become durable, so **no
        /// item is returned** and the system keeps the local copy and retries.
        ///
        /// Two header facts decide the code and both are worth stating.
        /// `NSFileProviderErrorLocalVersionConflictingWithServer` is documented as what a provider
        /// returns "in case the `NSFileProviderModifyItemFailOnConflict` option is passed", and
        /// that option is macOS 26.0 (`FILEPROVIDER_API_AVAILABILITY_SYNC_CONTROLS`) — so is the
        /// error code. Below 26 the symbol does not exist and inventing its raw value would be a
        /// guess dressed as an API.
        ///
        /// The retention clause 8 needs does **not** come from that code in either case: it comes
        /// from the Error-cases rule that "Any other error … will be considered to be transient and
        /// will cause the modification to be retried." Both arms land in that bucket, which is why
        /// the older systems lose nothing. What must never appear here is `excludedFromSync`,
        /// `notAuthenticated` or `cannotSynchronize` — the header has the system "back off until
        /// the next time it is signalled" for all three, and `excludedFromSync` specifically has it
        /// download the item and then call `deleteItem`.
        public static func conflictingWithServer() -> NSError {
            let message =
                "Your version of this file was not saved to Drive, so this Mac's copy is kept."
            if #available(macOS 26.0, *) {
                return NSError(
                    domain: NSFileProviderErrorDomain,
                    code: NSFileProviderError.localVersionConflictingWithServer.rawValue,
                    userInfo: [NSLocalizedDescriptionKey: message]
                )
            }
            return NSError(
                domain: NSCocoaErrorDomain,
                code: NSXPCConnectionReplyInvalid,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }

        private static func fileProviderError(
            _ code: NSFileProviderError.Code,
            failure: DriveWriteFailure
        ) -> NSError {
            annotate(
                NSError(domain: NSFileProviderErrorDomain, code: code.rawValue),
                failure: failure
            )
        }

        /// Everything with no mapping. `NSXPCConnectionReplyInvalid` is what the system would
        /// reconstruct anyway; naming it here means the original survives in the user info instead
        /// of being discarded on the way through.
        private static func unspecified(failure: DriveWriteFailure) -> NSError {
            let underlying = NSError(
                domain: DriveWriteErrorDomain,
                code: failure.status ?? -1,
                userInfo: [NSLocalizedDescriptionKey: failure.message]
            )
            return NSError(
                domain: NSCocoaErrorDomain,
                code: NSXPCConnectionReplyInvalid,
                userInfo: [
                    NSUnderlyingErrorKey: underlying,
                    NSLocalizedDescriptionKey: failure.message.isEmpty
                        ? "Google Drive rejected the change." : failure.message,
                ]
            )
        }

        private static func annotate(_ error: NSError, failure: DriveWriteFailure) -> NSError {
            var info = error.userInfo
            if info[NSLocalizedDescriptionKey] == nil, !failure.message.isEmpty {
                info[NSLocalizedDescriptionKey] = failure.message
            }
            return NSError(domain: error.domain, code: error.code, userInfo: info)
        }
    }

    /// The domain the *underlying* error carries. Never returned to the system on its own — it is
    /// in neither accepted domain, which is exactly why it is only ever nested.
    public let DriveWriteErrorDomain = "app.scrim.drive.write"

    /// Whether an error is one these callbacks are allowed to return at all.
    public enum WriteErrorDomainRule {
        public static let acceptedDomains: Set<String> = [
            NSCocoaErrorDomain,
            NSFileProviderErrorDomain,
        ]

        public static func isReturnable(_ error: NSError) -> Bool {
            acceptedDomains.contains(error.domain)
        }
    }
#endif
