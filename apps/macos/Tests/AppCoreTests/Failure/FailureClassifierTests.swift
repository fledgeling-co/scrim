import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC1–AC4 — the classifier's table, its totality, and the two inputs that are not conditions.
///
/// The table is the deliverable, so it is asserted row by row rather than through the surfaces
/// that consume it. Every assertion here is written to be able to fail: the negative sweeps
/// (AC3) enumerate real inputs rather than asserting a property of the enum, and the 403
/// discrimination (AC2) is driven from the same code path the shipping call sites use.
final class FailureClassifierTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_770_000_000)

    private func quota(usage: Int64, limit: Int64?) -> DriveQuotaSnapshot {
        DriveQuotaSnapshot(
            limitBytes: limit,
            usageBytes: usage,
            usageInDriveBytes: usage,
            fetchedAt: now
        )
    }

    private func driveBody(reason: String) -> Data {
        Data(
            """
            {"error":{"code":403,"message":"Rate Limit Exceeded",
            "errors":[{"domain":"usageLimits","reason":"\(reason)","message":"x"}]}}
            """.utf8
        )
    }

    // MARK: - AC1: the table, and totality

    func testEveryNamedInputMapsToExactlyOneExpectedCause() {
        let table: [(String, FailureInput, Classification)] = [
            (
                "notAuthenticated",
                .providerError(FailureClassifier.notAuthenticatedCode),
                .cause(.signedOut)
            ),
            (
                "insufficientQuota",
                .providerError(FailureClassifier.insufficientQuotaCode),
                .cause(.driveFull)
            ),
            (
                "serverUnreachable",
                .providerError(FailureClassifier.serverUnreachableCode),
                .cause(.offline)
            ),
            ("HTTP 429", .drive(status: 429), .cause(.rateLimited)),
            (
                "403 + userRateLimitExceeded",
                .drive(status: 403, body: driveBody(reason: "userRateLimitExceeded")),
                .cause(.rateLimited)
            ),
            (
                "403 + storage reason",
                .drive(status: 403, body: driveBody(reason: "storageQuotaExceeded")),
                .cause(.driveFull)
            ),
            ("HTTP 401", .drive(status: 401), .cause(.signedOut)),
            (
                "invalid_grant",
                FailureInput(driveStatus: 400, oauthErrorCode: "invalid_grant"),
                .cause(.signedOut)
            ),
            ("ENOSPC", .errno(ENOSPC), .cause(.localDiskPressure(.writeFailed))),
            (
                "unattributed eviction",
                .eviction(EvictionObservation(unattributedItemCount: 3, unattributedBytes: 900)),
                .cause(.localDiskPressure(.automaticEviction))
            ),
            ("transport unreachable", .transport(.unreachable), .cause(.offline)),
            ("an unrecognised error", .drive(status: 418), .cause(.other)),
            ("an unrecognised errno", .errno(EIO), .cause(.other)),
        ]

        for (name, input, expected) in table {
            XCTAssertEqual(FailureClassifier.classify(input), expected, name)
        }
    }

    /// Totality, asserted over a sweep rather than trusted from the return type: every input
    /// produces a result, and the same input always produces the same one.
    func testClassificationIsTotalAndDeterministic() {
        var inputs: [FailureInput] = [FailureInput(), .disconnectedDomain]
        for code in -1010...(-995) { inputs.append(.providerError(code)) }
        for status in [200, 301, 400, 401, 403, 404, 429, 500, 503] {
            inputs.append(.drive(status: status))
            inputs.append(.drive(status: status, quota: quota(usage: 10, limit: 100)))
        }
        for errno in [ENOSPC, EIO, EACCES, EPERM] { inputs.append(.errno(errno)) }
        for transport in [TransportFailure.unreachable, .timedOut, .other] {
            inputs.append(.transport(transport))
        }

        for input in inputs {
            let first = FailureClassifier.classify(input)
            XCTAssertEqual(first, FailureClassifier.classify(input), "not deterministic: \(input)")
            if case .cause(let cause) = first {
                XCTAssertTrue(
                    Cause.allCauses.contains(cause),
                    "\(cause) is outside the closed enumeration"
                )
            }
        }
    }

    /// The plan's closure test: every cause is produced by at least one input, so a case cannot be
    /// added and left unreachable.
    func testEveryCauseIsReachable() {
        let produced = Set(
            [
                FailureInput.providerError(FailureClassifier.notAuthenticatedCode),
                .providerError(FailureClassifier.insufficientQuotaCode),
                .providerError(FailureClassifier.serverUnreachableCode),
                .drive(status: 429),
                .errno(ENOSPC),
                .eviction(EvictionObservation(unattributedItemCount: 1, unattributedBytes: 1)),
                .drive(status: 418),
            ].compactMap { FailureClassifier.classify($0).cause }
        )
        for cause in Cause.allCauses {
            XCTAssertTrue(produced.contains(cause), "\(cause.diagnosticsKey) is unreachable")
        }
    }

    /// `isFault` is answered once, here, and the three normal-operation classes are not faults.
    func testFaultAnswersFollowDesign() {
        XCTAssertTrue(Cause.signedOut.isFault)
        XCTAssertTrue(Cause.driveFull.isFault)
        XCTAssertTrue(Cause.localDiskPressure(.writeFailed).isFault)
        XCTAssertFalse(Cause.rateLimited.isFault)
        XCTAssertFalse(Cause.offline.isFault)
        XCTAssertFalse(Cause.localDiskPressure(.automaticEviction).isFault)
        XCTAssertFalse(Cause.other.isFault, "an unclassified cause renders neutral, never as an error")
    }

    /// The classifier's answer and the shared store's `isFault` column must not drift apart: a row
    /// written by the extension is read back by the host, and if the two tables disagree the same
    /// condition renders one way in the popover and another on its own surface.
    func testCauseAndStoredErrorClassAgreeOnFault() {
        for cause in Cause.allCauses where cause != .other {
            XCTAssertEqual(
                cause.isFault,
                cause.errorClass.isFault,
                "\(cause.diagnosticsKey) disagrees with \(cause.errorClass.rawValue)"
            )
            XCTAssertEqual(
                Cause(errorClass: cause.errorClass),
                cause,
                "\(cause.diagnosticsKey) does not round-trip through the store's vocabulary"
            )
        }
    }

    // MARK: - AC2: the shared 403

    /// (a) The reason strings the corpus actually cites.
    func testRateLimitReasonsOnA403YieldRateLimiting() {
        for reason in ["rateLimitExceeded", "userRateLimitExceeded"] {
            XCTAssertEqual(
                FailureClassifier.classify(.drive(status: 403, body: driveBody(reason: reason))),
                .cause(.rateLimited),
                reason
            )
            // And the quota is not consulted: a rate-limited account at its storage ceiling must
            // still classify as rate limited.
            XCTAssertEqual(
                FailureClassifier.classify(
                    .drive(
                        status: 403,
                        body: driveBody(reason: reason),
                        quota: quota(usage: 200, limit: 200)
                    )
                ),
                .cause(.rateLimited),
                "\(reason) with a full quota"
            )
        }
    }

    /// (b) The storage side, against a response recorded from a live Drive account.
    ///
    /// Deliberately skipped, not deleted. Spec Q1: no reason string for storage exhaustion appears
    /// anywhere in `docs/deep-research/`, and `storageQuotaExceeded` is carried from
    /// `spec-SCR-0007.md` R19, itself uncited. Asserting our own invented string against our own
    /// table would pass while the shipping classifier misroutes a real 403 — the R1 defect this
    /// criterion exists to catch. Clause 4's cached-quota fallback is what covers the gap, and it
    /// is asserted below, unskipped.
    func testStorageReasonOnA403YieldsDriveFullAgainstALiveFixture() throws {
        throw XCTSkip(
            "Spec Q1 / AC2(b): needs a 403 captured from a live Drive account under real storage "
                + "exhaustion. No such fixture exists in the repo, and the corpus documents no "
                + "storage-exhaustion reason string. The cached-quota fallback (AC2c) covers the "
                + "storage side until one is recorded."
        )
    }

    /// (c) The fallback, which is assertable today, and clause 4's "never on the status code".
    func testAnAmbiguous403ResolvesAgainstTheCachedQuotaAndNeverTheStatus() {
        let atLimit = quota(usage: 200, limit: 200)
        let overLimit = quota(usage: 201, limit: 200)
        let underLimit = quota(usage: 10, limit: 200)

        for body in [nil, driveBody(reason: "somethingWeHaveNeverSeen")] as [Data?] {
            XCTAssertEqual(
                FailureClassifier.classify(.drive(status: 403, body: body, quota: atLimit)),
                .cause(.driveFull)
            )
            XCTAssertEqual(
                FailureClassifier.classify(.drive(status: 403, body: body, quota: overLimit)),
                .cause(.driveFull)
            )
            XCTAssertEqual(
                FailureClassifier.classify(.drive(status: 403, body: body, quota: underLimit)),
                .cause(.rateLimited)
            )
            // No cached quota: resolving either way would be defaulting on the status code.
            XCTAssertEqual(
                FailureClassifier.classify(.drive(status: 403, body: body, quota: nil)),
                .cause(.other),
                "a 403 with nothing to discriminate on must not guess"
            )
        }

        // An unlimited pooled quota omits `limit`; there is no ceiling to be at.
        XCTAssertEqual(
            FailureClassifier.classify(
                .drive(status: 403, quota: quota(usage: 9_000_000, limit: nil))
            ),
            .cause(.rateLimited)
        )
    }

    /// The two causes behind the shared 403 are never conflated, across all three parts.
    func testRateLimitingAndDriveFullAreNeverConflatedOnA403() {
        let rateInputs: [FailureInput] = [
            .drive(status: 403, body: driveBody(reason: "userRateLimitExceeded")),
            .drive(status: 403, body: driveBody(reason: "rateLimitExceeded")),
            .drive(status: 403, quota: quota(usage: 1, limit: 200)),
            .drive(status: 429),
        ]
        let fullInputs: [FailureInput] = [
            .drive(status: 403, quota: quota(usage: 200, limit: 200)),
            .providerError(FailureClassifier.insufficientQuotaCode),
        ]
        for input in rateInputs {
            XCTAssertNotEqual(FailureClassifier.classify(input), .cause(.driveFull))
        }
        for input in fullInputs {
            XCTAssertNotEqual(FailureClassifier.classify(input), .cause(.rateLimited))
        }
    }

    /// A7 — the 750 GB/day upload cap is throughput, not storage. Google documents it as
    /// `403: User rate limit exceeded`, which clause 4 already routes to rate limiting; buying
    /// storage would not lift it, so routing it to "Manage Drive storage" is the R1 misroute.
    func testTheDailyUploadCapDoesNotPresentAsDriveFull() {
        let classification = FailureClassifier.classify(
            .drive(
                status: 403,
                body: driveBody(reason: "userRateLimitExceeded"),
                quota: quota(usage: 200, limit: 200)
            )
        )
        XCTAssertEqual(classification, .cause(.rateLimited))
        XCTAssertNil(classification.cause?.primaryAction, "no action, and specifically not storage")
    }

    // MARK: - AC3: the two negative guarantees

    func testNoLocalConditionEverProducesDriveFull() {
        var inputs: [FailureInput] = [.errno(ENOSPC), .errno(EDQUOT), .errno(EIO)]
        inputs.append(.eviction(EvictionObservation(unattributedItemCount: 5, unattributedBytes: 1)))
        // Even with a full cached quota in scope, a local condition is a local condition.
        for var input in inputs {
            input.cachedQuota = quota(usage: 200, limit: 200)
            XCTAssertNotEqual(
                FailureClassifier.classify(input),
                .cause(.driveFull),
                "\(input) produced driveFull from a local condition"
            )
        }
    }

    func testNoDriveQuotaConditionEverProducesLocalDiskPressure() {
        let inputs: [FailureInput] = [
            .providerError(FailureClassifier.insufficientQuotaCode),
            .drive(status: 403, body: driveBody(reason: "storageQuotaExceeded")),
            .drive(status: 403, quota: quota(usage: 200, limit: 200)),
            .drive(status: 429),
        ]
        for input in inputs {
            let cause = FailureClassifier.classify(input).cause
            if case .localDiskPressure = cause {
                XCTFail("\(input) produced localDiskPressure from a Drive quota condition")
            }
        }
    }

    /// A shrink fully attributable to a recorded local run produces no cause at all.
    func testAFullyAttributedShrinkIsNotAFailure() {
        XCTAssertEqual(
            FailureClassifier.classify(
                .eviction(EvictionObservation(unattributedItemCount: 0, unattributedBytes: 0))
            ),
            .none(.attributedLocalOperation)
        )
    }

    // MARK: - AC4: the two non-conditions

    /// Asserted on the **value**, because `syncAnchorExpired` and `pageExpired` are the same raw
    /// value and cannot be told apart by name (`spec-SCR-0005.md`).
    func testTheAnchorExpiryCodeAndADisconnectedDomainAreNotConditions() {
        XCTAssertEqual(FailureClassifier.syncAnchorExpiredCode, -1002)
        XCTAssertEqual(
            FailureClassifier.classify(.providerError(-1002)),
            .none(.syncAnchorExpired)
        )
        XCTAssertNil(FailureClassifier.classify(.providerError(-1002)).cause)

        XCTAssertEqual(
            FailureClassifier.classify(.disconnectedDomain),
            .none(.domainDisconnected)
        )
        // A disconnected domain wins over a real failure arriving at the same time: pause is a
        // state, and a paused account has nothing to show the user.
        XCTAssertEqual(
            FailureClassifier.classify(
                FailureInput(
                    providerErrorCode: FailureClassifier.notAuthenticatedCode,
                    domainIsDisconnected: true
                )
            ),
            .none(.domainDisconnected)
        )

        for nonCondition in NonCondition.allCases {
            XCTAssertFalse(Classification.none(nonCondition).isFault)
            XCTAssertNil(Classification.none(nonCondition).cause)
        }
    }

    /// The framework codes match the shipping SDK, so a value that ever moves fails here rather
    /// than becoming a silent misclassification.
    func testFrameworkCodesMatchTheShippingSDK() {
        XCTAssertEqual(FailureClassifier.notAuthenticatedCode, -1000)
        XCTAssertEqual(FailureClassifier.syncAnchorExpiredCode, -1002)
        XCTAssertEqual(FailureClassifier.insufficientQuotaCode, -1003)
        XCTAssertEqual(FailureClassifier.serverUnreachableCode, -1004)
    }

    // MARK: - The NSError convenience

    func testNSErrorsReachTheSameAnswersAsTheirInputs() {
        XCTAssertEqual(
            FailureClassifier.classify(
                error: NSError(domain: NSFileProviderErrorDomain, code: -1000)
            ),
            .cause(.signedOut)
        )
        XCTAssertEqual(
            FailureClassifier.classify(error: URLError(.notConnectedToInternet)),
            .cause(.offline)
        )
        // A timeout is a slow server as often as an absent network, so it is not offline.
        XCTAssertEqual(
            FailureClassifier.classify(error: URLError(.timedOut)),
            .cause(.other)
        )
        XCTAssertEqual(
            FailureClassifier.classify(
                error: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
            ),
            .cause(.localDiskPressure(.writeFailed))
        )
        // The same numeric code in a different domain is a different error entirely.
        XCTAssertEqual(
            FailureClassifier.classify(error: NSError(domain: NSCocoaErrorDomain, code: -1002)),
            .cause(.other)
        )
    }

    func testTheDriveErrorBodyIsReadInBothShapes() {
        XCTAssertEqual(
            DriveErrorBody.reason(in: driveBody(reason: "userRateLimitExceeded")),
            "userRateLimitExceeded"
        )
        let newer = Data(
            """
            {"error":{"code":403,"status":"PERMISSION_DENIED",
            "details":[{"reason":"rateLimitExceeded"}]}}
            """.utf8
        )
        XCTAssertEqual(DriveErrorBody.reason(in: newer), "rateLimitExceeded")
        XCTAssertNil(DriveErrorBody.reason(in: Data("not json".utf8)))
    }
}
