import FileProvider
import Foundation
import XCTest

@testable import AppCore

/// Acceptance 6 and 7 — the clause-9 table, one row at a time, plus the property the whole table
/// exists to protect.
///
/// **`noSuchItem` makes the system delete the local copy** (`NSFileProviderReplicatedExtension.h`
/// L374–380). So the interesting assertion here is not that each row maps correctly; it is that
/// *nothing else* reaches that row. A test that only checked the happy mappings would pass on an
/// implementation that answered `noSuchItem` for a dropped connection, which is the defect that
/// loses a user's file.
final class FetchErrorClassifierTests: XCTestCase {

    // MARK: - Acceptance 6: every row

    func testEveryClause9RowMapsToItsExactDomainAndCode() {
        let rows: [(name: String, condition: FetchCondition, domain: String, code: Int, kind: FetchErrorKind)] = [
            (
                "HTTP 404 on alt=media",
                .http(status: 404, body: Data()),
                NSFileProviderErrorDomain,
                NSFileProviderError.noSuchItem.rawValue,
                .noSuchItem
            ),
            (
                "HTTP 410 on alt=media",
                .http(status: 410, body: Data()),
                NSFileProviderErrorDomain,
                NSFileProviderError.noSuchItem.rawValue,
                .noSuchItem
            ),
            (
                "HTTP 403 cannotDownloadAbusiveFile",
                .http(
                    status: 403,
                    body: FetchFixtures.driveErrorBody(reason: "cannotDownloadAbusiveFile")
                ),
                NSCocoaErrorDomain,
                NSFileReadNoPermissionError,
                .noPermission
            ),
            (
                "HTTP 403 with another permission reason",
                .http(
                    status: 403,
                    body: FetchFixtures.driveErrorBody(reason: "insufficientFilePermissions")
                ),
                NSCocoaErrorDomain,
                NSFileReadNoPermissionError,
                .noPermission
            ),
            (
                "HTTP 401 after a refresh attempt fails",
                .http(status: 401, body: Data()),
                NSFileProviderErrorDomain,
                NSFileProviderError.notAuthenticated.rawValue,
                .notAuthenticated
            ),
            (
                "offline",
                .transport(
                    NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
                ),
                NSFileProviderErrorDomain,
                NSFileProviderError.serverUnreachable.rawValue,
                .serverUnreachable
            ),
            (
                "DNS failure",
                .transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorDNSLookupFailed)),
                NSFileProviderErrorDomain,
                NSFileProviderError.serverUnreachable.rawValue,
                .serverUnreachable
            ),
            (
                "host unreachable",
                .transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)),
                NSFileProviderErrorDomain,
                NSFileProviderError.serverUnreachable.rawValue,
                .serverUnreachable
            ),
            (
                "Workspace-native MIME",
                .workspaceNative(name: "Quarterly plan"),
                NSCocoaErrorDomain,
                NSFileReadNoPermissionError,
                .noPermission
            ),
            (
                "HTTP 429",
                .http(status: 429, body: Data()),
                NSCocoaErrorDomain,
                NSXPCConnectionReplyInvalid,
                .transient
            ),
            (
                "HTTP 403 with a rate-limit reason",
                .http(
                    status: 403,
                    body: FetchFixtures.driveErrorBody(reason: "userRateLimitExceeded")
                ),
                NSCocoaErrorDomain,
                NSXPCConnectionReplyInvalid,
                .transient
            ),
            (
                "HTTP 500",
                .http(status: 500, body: Data()),
                NSCocoaErrorDomain,
                NSXPCConnectionReplyInvalid,
                .transient
            ),
            (
                "HTTP 503",
                .http(status: 503, body: Data()),
                NSCocoaErrorDomain,
                NSXPCConnectionReplyInvalid,
                .transient
            ),
            (
                "length mismatch",
                .lengthMismatch(expected: 100, actual: 40),
                NSCocoaErrorDomain,
                NSXPCConnectionReplyInvalid,
                .transient
            ),
            (
                "requestedVersion disagrees with the record",
                .versionMismatch(requested: "aa", stored: "bb"),
                NSCocoaErrorDomain,
                NSXPCConnectionReplyInvalid,
                .transient
            ),
            (
                "anything else — an NSURLError outside the connectivity set",
                .transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse)),
                NSCocoaErrorDomain,
                NSXPCConnectionReplyInvalid,
                .transient
            ),
        ]

        for row in rows {
            let classification = FetchErrorClassifier.classify(row.condition)
            XCTAssertEqual(classification.error.domain, row.domain, "domain for \(row.name)")
            XCTAssertEqual(classification.error.code, row.code, "code for \(row.name)")
            XCTAssertEqual(classification.kind, row.kind, "kind for \(row.name)")
        }
    }

    /// The header forbids returning an error from any other domain (L390).
    func testNoRowEverReturnsAnErrorOutsideThePermittedDomains() {
        let conditions: [FetchCondition] = [
            .http(status: 200, body: Data()),
            .http(status: 301, body: Data()),
            .http(status: 400, body: Data()),
            .http(status: 401, body: Data()),
            .http(status: 403, body: Data()),
            .http(status: 404, body: Data()),
            .http(status: 410, body: Data()),
            .http(status: 418, body: Data()),
            .http(status: 429, body: Data()),
            .http(status: 500, body: Data()),
            .http(status: 599, body: Data()),
            .transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)),
            .transport(NSError(domain: "SomeVendorDomain", code: 7)),
            .workspaceNative(name: "Doc"),
            .lengthMismatch(expected: 1, actual: 2),
            .versionMismatch(requested: "a", stored: "b"),
            .stagingDirectoryUnavailable(NSError(domain: "SomeVendorDomain", code: 9)),
            .unknownItem(identifier: "gdrive:x:myDrive:y"),
        ]
        for condition in conditions {
            let error = FetchErrorClassifier.classify(condition).error
            XCTAssertTrue(
                error.domain == NSCocoaErrorDomain || error.domain == NSFileProviderErrorDomain,
                "\(condition) produced \(error.domain), which the header forbids"
            )
        }
    }

    /// The catch-all keeps the source error, so a transient failure is diagnosable rather than
    /// merely retried.
    func testTheTransientRowCarriesTheSourceErrorUnderNSUnderlyingErrorKey() {
        let source = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        let error = FetchErrorClassifier.classify(.transport(source)).error
        let underlying = try? XCTUnwrap(error.userInfo[NSUnderlyingErrorKey] as? NSError)
        XCTAssertEqual(underlying?.domain, NSURLErrorDomain)
        XCTAssertEqual(underlying?.code, NSURLErrorTimedOut)
    }

    // MARK: - Acceptance 7: the destructive row has exactly one door

    /// The assertion that stops a flaky network deleting a user's file.
    func testNothingButADrive404Or410ProducesNoSuchItem() {
        var conditions: [FetchCondition] = [
            .transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)),
            .transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)),
            .transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)),
            .transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)),
            .transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorSecureConnectionFailed)),
            .transport(NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNRESET))),
            .workspaceNative(name: "Doc"),
            .lengthMismatch(expected: 10, actual: 3),
            .versionMismatch(requested: "a", stored: "b"),
            .unknownItem(identifier: "gdrive:x:myDrive:y"),
            .stagingDirectoryUnavailable(
                NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
            ),
        ]
        // Every HTTP status except the two that are allowed to.
        for status in 100...599 where status != 404 && status != 410 {
            conditions.append(.http(status: status, body: Data()))
        }

        for condition in conditions {
            let classification = FetchErrorClassifier.classify(condition)
            XCTAssertNotEqual(
                classification.kind,
                .noSuchItem,
                "\(condition) reached the row that deletes the user's local copy"
            )
            XCTAssertFalse(
                classification.error.domain == NSFileProviderErrorDomain
                    && classification.error.code == NSFileProviderError.noSuchItem.rawValue,
                "\(condition) produced a noSuchItem error"
            )
        }

        // **Positive control.** A loop that classified nothing would pass every assertion above,
        // so the same instrument has to see the row it is guarding.
        for status in [404, 410] {
            XCTAssertEqual(
                FetchErrorClassifier.classify(.http(status: status, body: Data())).kind,
                .noSuchItem,
                "HTTP \(status) must still reach noSuchItem — otherwise the guard above is vacuous"
            )
        }
    }

    /// Clause 18 — exactly two kinds ask SCR-0018 for a signal, and the other four must not,
    /// because a `transient` in that set would have the recovery path re-signalling a domain on
    /// every retry.
    func testOnlyNotAuthenticatedAndServerUnreachableAskForARecoverySignal() {
        for kind in FetchErrorKind.allCases {
            let expected = kind == .notAuthenticated || kind == .serverUnreachable
            XCTAssertEqual(kind.needsRecoverySignal, expected, "\(kind)")
        }
    }

    /// Clause 3 — an error already in a permitted domain comes back byte-identical, and is never
    /// reclassified.
    func testAStagingDirectoryErrorInAPermittedDomainIsReturnedUnchanged() {
        let original = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteVolumeReadOnlyError,
            userInfo: [NSLocalizedDescriptionKey: "read-only volume"]
        )
        let classification = FetchErrorClassifier.classify(
            .stagingDirectoryUnavailable(original)
        )
        XCTAssertEqual(classification.error, original)
        XCTAssertEqual(classification.error.domain, NSCocoaErrorDomain)
        XCTAssertEqual(classification.error.code, NSFileWriteVolumeReadOnlyError)
    }

    /// …and one from anywhere else is wrapped by the last row rather than handed back raw.
    func testAStagingDirectoryErrorFromAnotherDomainIsWrapped() {
        let original = NSError(domain: "VendorDomain", code: 42)
        let classification = FetchErrorClassifier.classify(
            .stagingDirectoryUnavailable(original)
        )
        XCTAssertEqual(classification.error.domain, NSCocoaErrorDomain)
        XCTAssertEqual(classification.error.code, NSXPCConnectionReplyInvalid)
        XCTAssertEqual(classification.error.userInfo[NSUnderlyingErrorKey] as? NSError, original)
    }

    /// The Workspace refusal names the fix rather than blaming the user (`DESIGN.md` L94), and is
    /// terminal rather than transient — a transient default would put every Google Doc in Finder
    /// into a silent, permanent download loop.
    func testTheWorkspaceRefusalNamesTheBrowserAndIsTerminal() {
        let classification = FetchErrorClassifier.classify(
            .workspaceNative(name: "Quarterly plan")
        )
        XCTAssertEqual(classification.kind, .noPermission)
        let message = classification.error.localizedDescription
        XCTAssertTrue(message.contains("Quarterly plan"), message)
        XCTAssertTrue(message.lowercased().contains("browser"), message)
        XCTAssertFalse(classification.kind.needsRecoverySignal)
    }
}
