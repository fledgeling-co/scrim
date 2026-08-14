import FileProvider
import Foundation
import XCTest

@testable import AppCore

/// R19 and AC12 — Drive's failures to the closed set of errors these callbacks may return.
///
/// The most valuable assertions here are the negative ones. Two codes are reachable-looking and
/// both destroy something, and an implementer reaching for either would pass a criterion phrased
/// as "returns an error".
final class WriteErrorMapperTests: XCTestCase {
    private func failure(
        status: Int? = nil,
        reason: String? = nil,
        message: String = "nope",
        transport: Bool = false
    ) -> DriveWriteFailure {
        DriveWriteFailure(
            status: status,
            reason: reason,
            message: message,
            isTransportFailure: transport
        )
    }

    // MARK: - AC12

    func testStorageQuotaExceededSurfacesAsInsufficientQuota() {
        let error = WriteErrorMapper.error(
            for: failure(status: 403, reason: "storagequotaexceeded"),
            operation: .modify
        )
        XCTAssertEqual(error.domain, NSFileProviderErrorDomain)
        XCTAssertEqual(error.code, NSFileProviderError.insufficientQuota.rawValue)
    }

    /// AC12's conditional second half. Nothing in the corpus describes how the 750 GB/day cap is
    /// signalled, so no failure class is invented for it — instead the raw status and `reason` are
    /// preserved so a live capture can be classified later. This asserts the preservation, which
    /// is the part that *is* buildable today.
    func testAnUnclassifiableRejectionKeepsItsRawStatusAndReason() {
        let raw = DriveWriteFailure.parse(
            status: 403,
            body: Data(
                """
                {"error":{"code":403,"message":"Upload limit exceeded.","errors":[
                  {"reason":"uploadLimitExceeded","message":"Upload limit exceeded."}]}}
                """.utf8
            )
        )
        XCTAssertEqual(raw.status, 403)
        XCTAssertEqual(raw.reason, "uploadlimitexceeded")
        XCTAssertFalse(raw.isQuotaExceeded, "an unknown 403 is not silently folded into Drive-full")
        XCTAssertFalse(raw.isRateLimited)
        XCTAssertEqual(raw.message, "Upload limit exceeded.")
        XCTAssertNotNil(raw.bodySnippet)
    }

    // MARK: - R19

    func testATransportFailureIsServerUnreachableAndConcludesNothingAboutTheAccount() {
        let error = WriteErrorMapper.error(
            for: failure(transport: true),
            operation: .modify,
            credentialsRefreshFailed: false
        )
        XCTAssertEqual(error.code, NSFileProviderError.serverUnreachable.rawValue)
        XCTAssertEqual(error.domain, NSFileProviderErrorDomain)
    }

    /// Assumption 4: a 401 means "refresh, then retry once". Reporting `notAuthenticated` before
    /// the refresh has failed makes the system back off "until the next time it is signalled" and
    /// tells a signed-in user they are signed out.
    func testA401IsOnlyNotAuthenticatedAfterARefreshHasItselfFailed() {
        let premature = WriteErrorMapper.error(
            for: failure(status: 401),
            operation: .modify,
            credentialsRefreshFailed: false
        )
        XCTAssertNotEqual(premature.code, NSFileProviderError.notAuthenticated.rawValue)
        XCTAssertEqual(premature.domain, NSCocoaErrorDomain)

        let settled = WriteErrorMapper.error(
            for: failure(status: 401),
            operation: .modify,
            credentialsRefreshFailed: true
        )
        XCTAssertEqual(settled.domain, NSFileProviderErrorDomain)
        XCTAssertEqual(settled.code, NSFileProviderError.notAuthenticated.rawValue)
    }

    /// The header states that a rejected deletion causes the system to re-create the item on disk,
    /// which is the honest outcome: the file still exists on Drive and Finder should show it again
    /// rather than pretending the delete worked.
    func testAPermissionRefusedDeleteIsRejectedRatherThanReportedAsDone() {
        let item = TestItem(itemIdentifier: UploadFixtures.identifier("f1"))
        let error = WriteErrorMapper.error(
            for: failure(status: 403, reason: "insufficientfilepermissions"),
            operation: .delete,
            item: item
        )
        XCTAssertEqual(error.domain, NSFileProviderErrorDomain)
        XCTAssertEqual(error.code, NSFileProviderError.deletionRejected.rawValue)

        // The same failure on a *modify* has no deletion to reject, so it must not borrow the code.
        let onModify = WriteErrorMapper.error(
            for: failure(status: 403, reason: "insufficientfilepermissions"),
            operation: .modify,
            item: item
        )
        XCTAssertNotEqual(onModify.code, NSFileProviderError.deletionRejected.rawValue)
    }

    func testAnUnmappedFailureIsWrappedRatherThanReturnedRaw() {
        let error = WriteErrorMapper.error(
            for: failure(status: 500, message: "Backend error"),
            operation: .modify
        )
        XCTAssertEqual(error.domain, NSCocoaErrorDomain)
        XCTAssertEqual(error.code, NSXPCConnectionReplyInvalid)
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        XCTAssertEqual(underlying?.domain, DriveWriteErrorDomain)
        XCTAssertEqual(underlying?.code, 500)
        XCTAssertEqual(error.localizedDescription, "Backend error")
    }

    /// The closed list, asserted as a list. Every error this feature can produce is in one of the
    /// two accepted domains; anything else is reconstructed by the system as
    /// `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid` with the original discarded.
    func testEveryErrorThisFeatureProducesIsInAnAcceptedDomain() {
        let item = TestItem(itemIdentifier: UploadFixtures.identifier("f1"))
        let produced: [NSError] = [
            WriteErrorMapper.error(for: failure(status: 403, reason: "storagequotaexceeded"), operation: .modify),
            WriteErrorMapper.error(for: failure(status: 401), operation: .modify, credentialsRefreshFailed: true),
            WriteErrorMapper.error(for: failure(transport: true), operation: .create),
            WriteErrorMapper.error(for: failure(status: 403, reason: "insufficientfilepermissions"), operation: .delete, item: item),
            WriteErrorMapper.error(for: failure(status: 500), operation: .create),
            WriteErrorMapper.directoryNotEmpty(),
            WriteErrorMapper.overSizeLimit(totalBytes: DriveUploadLimits.maximumFileBytes + 1),
            WriteErrorMapper.cancelled(),
            LocalChangeCoordinator.wrap(
                NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut),
                operation: .modify
            ),
        ]
        for error in produced {
            XCTAssertTrue(
                WriteErrorDomainRule.isReturnable(error),
                "\(error.domain) is not one the header accepts"
            )
        }
    }

    /// A raw `NSURLError` is in neither accepted domain, so it is wrapped rather than returned —
    /// and the original survives underneath rather than being discarded on the way through.
    func testARawURLErrorIsWrappedWithTheOriginalUnderneath() {
        let raw = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        let wrapped = LocalChangeCoordinator.wrap(raw, operation: .modify)
        XCTAssertEqual(wrapped.domain, NSCocoaErrorDomain)
        XCTAssertEqual(wrapped.code, NSXPCConnectionReplyInvalid)
        XCTAssertEqual((wrapped.userInfo[NSUnderlyingErrorKey] as? NSError)?.domain, NSURLErrorDomain)
    }

    /// An error that is already returnable passes through unchanged — wrapping it again would
    /// bury a `directoryNotEmpty` the system knows how to act on.
    func testAnAlreadyReturnableErrorIsNotWrappedAgain() {
        let raw = WriteErrorMapper.directoryNotEmpty()
        let passed = LocalChangeCoordinator.wrap(raw, operation: .delete)
        XCTAssertEqual(passed.code, NSFileProviderError.directoryNotEmpty.rawValue)
        XCTAssertNil(passed.userInfo[NSUnderlyingErrorKey])
    }

    /// The codes named only to be refused. `excludedFromSync` has the system download the item and
    /// every descendant and then issue `deleteItem` for it — which clause 18 maps to
    /// `files.delete`, so returning it on a Doc the user merely edited destroys the document.
    func testTheDestructiveCodesAreNamedAndNeverProduced() {
        XCTAssertTrue(WriteErrorMapper.destructiveCodes.contains(.excludedFromSync))
        XCTAssertTrue(WriteErrorMapper.destructiveCodes.contains(.cannotSynchronize))

        let item = TestItem(itemIdentifier: UploadFixtures.identifier("f1"))
        let statuses: [Int?] = [nil, 400, 401, 403, 404, 409, 429, 500, 503]
        let reasons = [nil, "storagequotaexceeded", "insufficientfilepermissions", "ratelimitexceeded"]
        for status in statuses {
            for reason in reasons {
                for operation in [WriteOperationKind.create, .modify, .delete] {
                    let error = WriteErrorMapper.error(
                        for: failure(status: status, reason: reason),
                        operation: operation,
                        item: item,
                        credentialsRefreshFailed: true
                    )
                    guard error.domain == NSFileProviderErrorDomain else { continue }
                    for code in WriteErrorMapper.destructiveCodes {
                        XCTAssertNotEqual(
                            error.code,
                            code.rawValue,
                            "\(String(describing: status))/\(reason ?? "-") produced \(code)"
                        )
                    }
                }
            }
        }
    }
}
