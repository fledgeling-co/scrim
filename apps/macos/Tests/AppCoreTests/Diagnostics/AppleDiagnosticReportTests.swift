import XCTest

@testable import AppCore

/// R10–R12, AC8, AC9 — the secondary "also send a report to Apple" action.
///
/// The whole point of these assertions is **absence of effect**: the control is off by default,
/// its failure changes nothing about the saved bundle, and nothing it does can raise an alert.
final class AppleDiagnosticReportTests: XCTestCase {
    private final class RecordingReporter: AppleDiagnosticReporting, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [(DomainIdentifier, String?, String)] = []
        var failure: Error?

        func requestDiagnosticCollection(
            for identifier: DomainIdentifier,
            itemIdentifier: String?,
            symptom: String
        ) async throws {
            lock.lock()
            calls.append((identifier, itemIdentifier, symptom))
            let error = failure
            lock.unlock()
            if let error { throw error }
        }
    }

    private struct Throttled: Error {}

    private func identifier() throws -> DomainIdentifier {
        try XCTUnwrap(DomainIdentifier(rawValue: "9E1D2C3B-4A59-4F60-8B71-2C3D4E5F6071"))
    }

    /// AC8 — below macOS 15.4 the control is absent, so the request is never made. Above it, the
    /// call goes through. Both halves are asserted against the injected support flag rather than
    /// against the running OS, because a suite that only ever runs on one of them asserts nothing.
    func testTheRequestIsNotMadeBelowFifteenPointFour() async throws {
        let reporter = RecordingReporter()
        let outcome = await AppleDiagnosticReportRequest(reporter: reporter, isSupported: false)
            .send(for: try identifier(), itemIdentifier: nil, symptom: "Finder shows nothing")

        XCTAssertEqual(outcome, .unsupported)
        XCTAssertEqual(reporter.calls.count, 0)
    }

    func testTheRequestIsMadeExactlyOnceWhenSupported() async throws {
        let reporter = RecordingReporter()
        let outcome = await AppleDiagnosticReportRequest(reporter: reporter, isSupported: true)
            .send(for: try identifier(), itemIdentifier: nil, symptom: "Finder shows nothing")

        XCTAssertEqual(outcome, .accepted)
        XCTAssertEqual(reporter.calls.count, 1)
        XCTAssertNil(reporter.calls.first?.1, "R10 — the root container when there is no item")
    }

    /// AC9 — with the request stubbed to fail, the stub records exactly one call and the result is
    /// an outcome value. **There is no throwing path out of this type**, which is what makes R12's
    /// "raises no error alert" a property of the code rather than of every caller.
    func testAFailedRequestIsReportedAsAnOutcomeAndNeverThrows() async throws {
        let reporter = RecordingReporter()
        reporter.failure = Throttled()

        let outcome = await AppleDiagnosticReportRequest(reporter: reporter, isSupported: true)
            .send(for: try identifier(), itemIdentifier: nil, symptom: "Finder shows nothing")

        XCTAssertEqual(reporter.calls.count, 1)
        guard case .notAccepted = outcome else {
            return XCTFail("a throttle or decline must be reported, not thrown: \(outcome)")
        }
    }

    /// AC9's substantive half, and the one the out-of-family review found missing from the spec's
    /// original wording: the **saved bundle is byte-identical** whether the Apple request
    /// succeeded, failed, or was never made. R12 says R10 never gates R1, and this is that.
    func testTheSavedBundleIsUnaffectedByTheAppleRequest() async throws {
        let redaction = Redaction(salt: Data(repeating: 7, count: 32), vault: SecretVault())
        let input = try bundleInput()

        let withoutRequest = try DiagnosticsReport.build(from: input, redaction: redaction)
            .serialized()

        let reporter = RecordingReporter()
        reporter.failure = Throttled()
        let outcome = await AppleDiagnosticReportRequest(reporter: reporter, isSupported: true)
            .send(for: try identifier(), itemIdentifier: nil, symptom: "Finder shows nothing")
        guard case .notAccepted = outcome else { return XCTFail("expected a decline") }

        let withRequest = try DiagnosticsReport.build(from: input, redaction: redaction)
            .serialized()

        XCTAssertEqual(withRequest, withoutRequest)
        // The control: the comparison is over something non-empty, so two empty reports cannot
        // pass it.
        XCTAssertGreaterThan(withoutRequest.count, 200)
    }

    /// R11 — the outcome vocabulary carries no case meaning "a report was sent". The header is
    /// explicit that a non-error completion "will return whether the call was allowed or not - not
    /// if it suceed", and the copy has nothing stronger available to say.
    func testThereIsNoOutcomeMeaningAReportWasSent() {
        let all: [AppleDiagnosticReportOutcome] = [
            .accepted, .notAccepted(reason: "throttled"), .unsupported,
        ]
        for outcome in all {
            let described = String(describing: outcome).lowercased()
            XCTAssertFalse(described.contains("sent"), described)
            XCTAssertFalse(described.contains("delivered"), described)
        }
        XCTAssertEqual(AppleDiagnosticReportAvailability.minimumOSVersion, "15.4")
    }

    private func bundleInput() throws -> DiagnosticsInput {
        var built = DiagnosticsInput(
            collectedAt: Date(timeIntervalSince1970: 1_780_000_000),
            environment: DiagnosticsReport.Environment(
                appVersion: "2026.1.0",
                appBuild: "118",
                extensionVersion: "2026.1.0",
                extensionBuild: "118",
                osVersion: "26.6"
            ),
            verboseLogging: .off
        )
        built.domains = [
            DiagnosticsInput.DomainInput(
                snapshot: DomainSnapshot(
                    identifier: try identifier(),
                    displayName: "luke@rhodes.gg"
                ),
                hasAccountRow: true,
                itemsEnumerated: 18_402
            )
        ]
        return built
    }
}
