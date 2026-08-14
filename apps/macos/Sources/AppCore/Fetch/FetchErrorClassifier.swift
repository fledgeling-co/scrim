#if canImport(FileProvider)
    import FileProvider
    import Foundation

    /// What the system will *do* with the error we return — the only distinction that matters
    /// outside this file.
    ///
    /// `NSFileProviderReplicatedExtension.h` L372–395 closes the taxonomy: exactly four outcomes
    /// stop the system retrying, and everything else is retried forever. So a state this feature
    /// wants to surface as "we cannot do this" has to be one of `noSuchItem`, `noPermission`,
    /// `notAuthenticated` or `serverUnreachable`, or it becomes an invisible loop.
    ///
    /// `noSuchItem` is the destructive one: the system deletes the local copy and re-creates
    /// through `createItemBasedOnTemplate` (L374–380). Nothing but an explicit Drive 404 or 410 on
    /// the media request may produce it (clause 10).
    public enum FetchErrorKind: String, Sendable, Equatable, CaseIterable {
        /// Destructive. Drive 404/410 on `files.get?alt=media` and nothing else.
        case noSuchItem
        /// Presented and stopped. `NSFileReadNoPermissionError`.
        case noPermission
        /// Presented; the system backs off until the domain is signalled (clause 18).
        case notAuthenticated
        /// Presented; same backoff-until-signalled contract (clause 18).
        case serverUnreachable
        /// The system's transient class — retried, indefinitely.
        case transient
        /// `NSUserCancelledError`. Not an error the system retries; the read simply failed.
        case cancelled

        /// Clause 18 — the two outcomes that stop the system and need something to re-signal the
        /// domain before the file can materialize again.
        public var needsRecoverySignal: Bool {
            self == .notAuthenticated || self == .serverUnreachable
        }
    }

    /// Everything that can make a fetch fail, as data.
    ///
    /// The classifier is a pure function over this because the alternative — `if` statements at
    /// the call site — is how a transient network failure becomes a `noSuchItem` and deletes a
    /// user's file. A value type can be enumerated in a table test; a control-flow graph cannot.
    public enum FetchCondition: Sendable {
        /// A completed HTTP exchange. `body` is a bounded prefix of the response, read only when
        /// the status is not a success.
        case http(status: Int, body: Data)
        /// A `URLSession` failure with no usable HTTP response.
        case transport(NSError)
        /// Clause 15 — a Workspace-native MIME reached the seam's default implementation.
        case workspaceNative(name: String)
        /// Clause 16 — the staged file's length disagrees with Drive's `size`.
        case lengthMismatch(expected: Int64, actual: Int64)
        /// Clause 8 — `requestedVersion` was non-nil and disagreed with the captured record.
        case versionMismatch(requested: String, stored: String)
        /// Clause 3 — `temporaryDirectoryURL()` threw.
        case stagingDirectoryUnavailable(NSError)
        /// The store has no row for this identifier, or the identifier is not one we minted.
        ///
        /// Deliberately **not** `noSuchItem`. Trashed-state and deletion detection is SCR-0005's
        /// delta sync, which removes the item from the domain before a fetch is issued (clause
        /// 10); a missing row here means the delta has not caught up, and answering `noSuchItem`
        /// on that race would delete the local copy of a file that still exists.
        case unknownItem(identifier: String)
    }

    /// The clause-9 table, and nothing else.
    public enum FetchErrorClassifier {
        /// Drive's own reason for a file its abuse scanner will not serve.
        static let abusiveFileReason = "cannotdownloadabusivefile"

        /// The `NSURLError` codes that mean *the network is not there* rather than *this transfer
        /// went wrong*.
        ///
        /// The set is deliberately narrow. `serverUnreachable` stops the system retrying until
        /// the domain is signalled (L383–384), so a code landing here that merely describes a bad
        /// transfer would leave the file cloud-only until the user tried again by hand.
        /// `NSURLErrorTimedOut` and `NSURLErrorNetworkConnectionLost` are therefore **not** in it
        /// — they are transient and retried (acceptance 7).
        static let connectivityCodes: Set<Int> = [
            NSURLErrorNotConnectedToInternet,
            NSURLErrorCannotFindHost,
            NSURLErrorCannotConnectToHost,
            NSURLErrorDNSLookupFailed,
            NSURLErrorInternationalRoamingOff,
            NSURLErrorDataNotAllowed,
        ]

        public struct Classification: Sendable {
            public let kind: FetchErrorKind
            public let error: NSError

            public init(kind: FetchErrorKind, error: NSError) {
                self.kind = kind
                self.error = error
            }
        }

        /// One row of the table per call. Every returned error is in `NSCocoaErrorDomain` or
        /// `NSFileProviderErrorDomain` — the header forbids anything else (L390), so nothing is
        /// ever handed back "as-is" from `NSURLErrorDomain`.
        public static func classify(_ condition: FetchCondition) -> Classification {
            switch condition {
            case let .http(status, body):
                return classifyHTTP(status: status, body: body)

            case let .transport(error):
                if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled {
                    return Classification(kind: .cancelled, error: cancelled())
                }
                if error.domain == NSURLErrorDomain, connectivityCodes.contains(error.code) {
                    return Classification(
                        kind: .serverUnreachable,
                        error: fileProvider(
                            .serverUnreachable,
                            description: "Scrim can't reach Google Drive right now. "
                                + "It will pick this up when the connection is back.",
                            underlying: error
                        )
                    )
                }
                // Everything else, including a timeout and a dropped connection: transient, so
                // the system retries. This is the row acceptance 7 pins — it must never be
                // `noSuchItem`.
                return transientClassification(underlying: error)

            case let .workspaceNative(name):
                return Classification(
                    kind: .noPermission,
                    error: cocoa(
                        NSFileReadNoPermissionError,
                        description: "\(name) is a Google Docs file, which lives in Drive rather "
                            + "than as a file on your Mac. Open it in your browser with Open in Drive."
                    )
                )

            case let .lengthMismatch(expected, actual):
                return transientClassification(
                    underlying: NSError(
                        domain: NSCocoaErrorDomain,
                        code: NSFileReadCorruptFileError,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "Drive said \(expected) bytes and sent \(actual)."
                        ]
                    )
                )

            case let .versionMismatch(requested, stored):
                // The row exists because the taxonomy is closed: left to the catch-all it is
                // indistinguishable from any other transient failure, and a `requestedVersion`
                // Drive can no longer produce would retry forever with nothing naming why.
                return transientClassification(
                    underlying: NSError(
                        domain: NSCocoaErrorDomain,
                        code: NSFileReadUnknownError,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "The system asked for content version \(requested); "
                                + "the metadata record holds \(stored)."
                        ]
                    )
                )

            case let .stagingDirectoryUnavailable(error):
                // Clause 3 — returned unchanged where it is already in a permitted domain, and
                // never reclassified as `noSuchItem`.
                if error.domain == NSCocoaErrorDomain || error.domain == NSFileProviderErrorDomain {
                    return Classification(kind: kind(ofPermittedDomainError: error), error: error)
                }
                return transientClassification(underlying: error)

            case let .unknownItem(identifier):
                return transientClassification(
                    underlying: NSError(
                        domain: NSCocoaErrorDomain,
                        code: NSFileReadUnknownError,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "No metadata record for \(identifier) yet."
                        ]
                    )
                )
            }
        }

        /// `NSUserCancelledError` in `NSCocoaErrorDomain` — the cancellation contract (L397–401).
        public static func cancelled() -> NSError {
            NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        }

        // MARK: - HTTP

        private static func classifyHTTP(status: Int, body: Data) -> Classification {
            let fields = DriveErrorClassifier.errorFields(from: body)
            let reasons = Set(fields.reasons)

            switch status {
            case 200..<300:
                // Not a failure; only ever reached if a caller classifies a success by mistake.
                return transientClassification(
                    underlying: NSError(
                        domain: NSCocoaErrorDomain,
                        code: NSFileReadUnknownError,
                        userInfo: [
                            NSLocalizedDescriptionKey: "HTTP \(status) classified as a failure."
                        ]
                    )
                )

            case 404, 410:
                // The one destructive row, and the only door to it.
                return Classification(
                    kind: .noSuchItem,
                    error: fileProvider(
                        .noSuchItem,
                        description: "Google Drive no longer has this file.",
                        underlying: nil
                    )
                )

            case 401:
                // Reached only after the refresh attempt in `ContentFetcher` has already failed;
                // a first 401 forces a token refresh and retries rather than landing here.
                return Classification(
                    kind: .notAuthenticated,
                    error: fileProvider(
                        .notAuthenticated,
                        description: "Scrim needs you to sign in to this Google account again.",
                        underlying: nil
                    )
                )

            case 403:
                // A rate-limit 403 and a permission 403 are the same status and opposite
                // responses. The reason field is what separates them.
                if reasons.contains(where: DriveErrorClassifier.rateLimitReasons.contains) {
                    return transientClassification(underlying: httpError(status: status, body: body))
                }
                // Everything else on a 403 — including `cannotDownloadAbusiveFile` — is a
                // permission answer. The table names exactly two 403 outcomes and this is the
                // other one; treating an unrecognised 403 as transient instead would put the file
                // into a silent permanent retry loop, which is the failure mode clause 15 exists
                // to avoid.
                let abusive = reasons.contains(abusiveFileReason)
                return Classification(
                    kind: .noPermission,
                    error: cocoa(
                        NSFileReadNoPermissionError,
                        description: abusive
                            ? "Google Drive won't serve this file automatically because its "
                                + "scanner flagged it. Download it from Drive in your browser."
                            : "This Google account can't download this file. Ask the owner for "
                                + "access, or open it in Drive in your browser.",
                        underlying: httpError(status: status, body: body)
                    )
                )

            default:
                // 429, every 5xx, and every other status: the system's transient class.
                return transientClassification(underlying: httpError(status: status, body: body))
            }
        }

        // MARK: - Construction

        /// The catch-all the header prescribes: `NSCocoaErrorDomain` /
        /// `NSXPCConnectionReplyInvalid` with the source error under `NSUnderlyingErrorKey`.
        static func transientClassification(underlying: NSError) -> Classification {
            Classification(
                kind: .transient,
                error: NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSXPCConnectionReplyInvalid,
                    userInfo: [
                        NSUnderlyingErrorKey: underlying,
                        NSLocalizedDescriptionKey:
                            underlying.localizedDescription.isEmpty
                            ? "Scrim will try this download again."
                            : underlying.localizedDescription,
                    ]
                )
            )
        }

        private static func httpError(status: Int, body: Data) -> NSError {
            NSError(
                domain: NSCocoaErrorDomain,
                code: NSFileReadUnknownError,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Drive answered HTTP \(status): \(DriveErrorClassifier.detail(from: body))"
                ]
            )
        }

        private static func fileProvider(
            _ code: NSFileProviderError.Code,
            description: String,
            underlying: NSError?
        ) -> NSError {
            var info: [String: Any] = [NSLocalizedDescriptionKey: description]
            if let underlying { info[NSUnderlyingErrorKey] = underlying }
            return NSError(
                domain: NSFileProviderErrorDomain,
                code: code.rawValue,
                userInfo: info
            )
        }

        private static func cocoa(
            _ code: Int,
            description: String,
            underlying: NSError? = nil
        ) -> NSError {
            var info: [String: Any] = [NSLocalizedDescriptionKey: description]
            if let underlying { info[NSUnderlyingErrorKey] = underlying }
            return NSError(domain: NSCocoaErrorDomain, code: code, userInfo: info)
        }

        /// Clause 3's pass-through needs a kind for an error it did not construct, because the
        /// recovery notifier (clause 18) branches on it.
        private static func kind(ofPermittedDomainError error: NSError) -> FetchErrorKind {
            if error.domain == NSFileProviderErrorDomain {
                switch error.code {
                case NSFileProviderError.noSuchItem.rawValue: return .noSuchItem
                case NSFileProviderError.notAuthenticated.rawValue: return .notAuthenticated
                case NSFileProviderError.serverUnreachable.rawValue: return .serverUnreachable
                default: return .transient
                }
            }
            switch error.code {
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return .noPermission
            case NSUserCancelledError: return .cancelled
            default: return .transient
            }
        }
    }
#endif
