import XCTest

@testable import AppCore

/// R5–R8, AC3–AC6 — **the criterion that matters**, and the reason `Redaction` was built before
/// anything else in this feature.
///
/// The shape is SCR-0002's A13 and is used for the same reason: a negative assertion over a
/// serialized artifact passes just as happily when the artifact is empty, when the builder threw,
/// or when the field was never populated. Every test below that asserts an absence is paired with
/// a **positive control** — a known non-secret value that *does* appear in the same output — so a
/// report over no rows cannot pass.
final class RedactionTests: XCTestCase {
    // MARK: - Fixtures

    /// Two kinds, because the two mechanisms fail in different places.
    ///
    /// The vault fixtures look nothing like a credential — they are exactly the shape this repo's
    /// existing `TokenFixtures` uses — so only exact-value matching can catch them. The shaped
    /// fixtures are never registered anywhere, so only the pattern scan can. A test using one kind
    /// would report a working boundary while half of it was missing.
    private enum Fixtures {
        static let refreshToken = "fixture-refresh-token-9f2a41cc"
        static let accessToken = "fixture-access-token-4d7e6b11"
        static let authorizationCode = "fixture-auth-code-2b71fe03"
        static let authorizationHeader = "fixture-authorization-header-5ac9"

        static let googleAccessToken = "ya29.a0AfB_byC3nQq1exampleTokenMaterialXYZ0123456789"
        static let googleRefreshToken = "1//0gExampleRefreshTokenMaterialABCDEFGH123456789"
        static let bearerHeader = "Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.body.signature"
        static let longOpaqueRun = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-AbCdEfGh"

        static let all = [
            refreshToken, accessToken, authorizationCode, authorizationHeader,
            googleAccessToken, googleRefreshToken, bearerHeader, longOpaqueRun,
        ]
    }

    private func vaultWithFixtures() -> SecretVault {
        let vault = SecretVault()
        for value in [
            Fixtures.refreshToken, Fixtures.accessToken, Fixtures.authorizationCode,
            Fixtures.authorizationHeader,
        ] {
            vault.register(value)
        }
        return vault
    }

    private func identifier(_ raw: String) throws -> DomainIdentifier {
        try XCTUnwrap(DomainIdentifier(rawValue: raw))
    }

    // MARK: - AC3/AC4 — no secret reaches the report, in any file, at any depth

    func testNoFixtureSecretSurvivesIntoTheSerializedReport() throws {
        let redaction = Redaction(vault: vaultWithFixtures())
        let input = try secretSoakedInput()

        let report = DiagnosticsReport.build(from: input, redaction: redaction)
        let serialized = try report.serialized()
        let text = try XCTUnwrap(String(data: serialized, encoding: .utf8))

        for secret in Fixtures.all {
            XCTAssertEqual(
                text.components(separatedBy: secret).count - 1,
                0,
                "'\(secret)' survived into the report"
            )
        }

        // The positive controls. Without these the assertions above are satisfied by any report
        // that failed to include anything at all.
        XCTAssertTrue(text.contains("2026.1.0"), "the app version must be in the report")
        XCTAssertTrue(
            text.contains("1aBcDeFgHiJkLmNoPqRsTuVwXyZ012345"),
            "A5 — Drive fileIds stay unredacted, and one is present"
        )
        XCTAssertTrue(
            text.contains("Reading changes from Drive"),
            "the checklist rows must be in the report"
        )
        XCTAssertTrue(
            text.contains("this line carries no credential"),
            "a clean log line must survive; otherwise the redaction is dropping everything"
        )
    }

    /// AC4 — a token interpolated into a message *string* is a value, not a field, and an
    /// allowlist over keys cannot see it. The line is dropped whole rather than masked.
    func testALogLineCarryingATokenInItsMessageIsDroppedEntirely() throws {
        let redaction = Redaction(vault: SecretVault())
        let clean = DiagnosticsInput.LogEntryInput(
            timestamp: Date(timeIntervalSince1970: 1),
            subsystem: "scrim.fledgeling.app",
            category: "auth",
            level: "notice",
            message: "refreshed the connection for one account"
        )
        let poisoned = DiagnosticsInput.LogEntryInput(
            timestamp: Date(timeIntervalSince1970: 2),
            subsystem: "scrim.fledgeling.app",
            category: "auth",
            level: "notice",
            message: "refreshing with \(Fixtures.googleAccessToken) now"
        )

        let report = DiagnosticsReport.build(
            from: try input(logEntries: [clean, poisoned]),
            redaction: redaction
        )

        XCTAssertEqual(report.logEntries.count, 1, "the poisoned entry must not be present at all")
        XCTAssertEqual(report.logEntries.first?.message, clean.message)
        // Not even the shell of it: a surviving timestamp and subsystem is a record that
        // something was there, at the exact instant a token was logged.
        XCTAssertFalse(
            report.logEntries.contains { $0.timestamp == poisoned.timestamp },
            "a masked-message entry would leave the timestamp behind"
        )
        XCTAssertTrue(
            report.notes.contains { $0.contains("1 log entries were dropped") },
            "the drop must be visible in the bundle, or a missing line reads as a quiet log"
        )
    }

    // MARK: - AC5/AC6 — names

    func testAFileNameIsReplacedByASixteenCharacterHash() throws {
        let redaction = Redaction()
        let hashed = redaction.hashedName("Q3-forecast.xlsx")

        XCTAssertFalse(hashed.contains("Q3-forecast"))
        let pattern = try NSRegularExpression(pattern: "^name-[0-9a-f]{16}$")
        XCTAssertEqual(
            pattern.numberOfMatches(in: hashed, range: NSRange(hashed.startIndex..., in: hashed)),
            1,
            "AC5's own regex must match: \(hashed)"
        )
    }

    func testOneNameHashesIdenticallyWithinABundleAndDiffersAcrossBundles() {
        let first = Redaction()
        let second = Redaction()

        // Within one bundle, one name is one hash — which is the whole reason names are hashed
        // rather than dropped: a support conversation needs to see the same item twice.
        XCTAssertEqual(first.hashedName("Q3-forecast.xlsx"), first.hashedName("Q3-forecast.xlsx"))
        XCTAssertNotEqual(first.hashedName("Q3-forecast.xlsx"), first.hashedName("Q4-forecast.xlsx"))

        // AC6 — two consecutive collections of an unchanged domain produce different hashes,
        // because the salt is fresh per bundle and is never written into it.
        XCTAssertNotEqual(
            first.hashedName("Q3-forecast.xlsx"),
            second.hashedName("Q3-forecast.xlsx")
        )
    }

    func testTheSaltIsThirtyTwoBytesAndDiffersEachTime() {
        let first = Redaction.freshSalt()
        let second = Redaction.freshSalt()
        XCTAssertEqual(first.count, 32)
        XCTAssertEqual(second.count, 32)
        XCTAssertNotEqual(first, second)
    }

    func testAPathKeepsItsDepthAndLosesEveryComponent() {
        let hashed = Redaction().hashedPath("/Clients/Acme/Q3-forecast.xlsx")
        XCTAssertEqual(hashed.split(separator: "/", omittingEmptySubsequences: false).count, 4)
        for component in ["Clients", "Acme", "Q3-forecast"] {
            XCTAssertFalse(hashed.contains(component), hashed)
        }
    }

    /// AC5 — a real conflict row is where a name actually enters a bundle, so the hash has to be
    /// reachable through the report and not only through the helper.
    func testConflictNamesReachTheReportOnlyAsHashes() throws {
        let redaction = Redaction()
        let report = DiagnosticsReport.build(from: try secretSoakedInput(), redaction: redaction)
        let text = try XCTUnwrap(String(data: try report.serialized(), encoding: .utf8))

        XCTAssertFalse(text.contains("Q3-forecast"), "a real file name reached the bundle")
        let pattern = try NSRegularExpression(pattern: "name-[0-9a-f]{16}")
        XCTAssertGreaterThan(
            pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)),
            0,
            "AC5 requires at least one hashed name entry"
        )
    }

    // MARK: - R8 — the field allowlist

    func testAFieldIsCopiedOnlyWhenItsKeyIsOnTheAllowlist() {
        let redaction = Redaction(vault: SecretVault())
        let filtered = redaction.allowedFields([
            "appVersion": "2026.1.0",
            "refreshToken": "anything at all",
            "somethingAddedNextMonth": "a value nobody reviewed",
        ])

        XCTAssertEqual(filtered["appVersion"], "2026.1.0")
        XCTAssertNil(filtered["refreshToken"])
        XCTAssertNil(
            filtered["somethingAddedNextMonth"],
            "R8 — a new field is absent until someone puts its key on the list"
        )
    }

    /// The allowlist decides which questions may be answered; it does not make any answer safe.
    func testAnAllowedKeyWithATokenShapedValueIsStillDropped() {
        let filtered = Redaction(vault: SecretVault()).allowedFields([
            "message": "Authorization: \(Fixtures.bearerHeader)"
        ])
        XCTAssertNil(filtered["message"])
    }

    // MARK: - R8 — the shape scan, and what it does not catch

    func testEveryTokenShapeTheSpecNamesIsMatched() {
        for shaped in [
            Fixtures.googleAccessToken, Fixtures.googleRefreshToken, Fixtures.bearerHeader,
            Fixtures.longOpaqueRun,
        ] {
            XCTAssertTrue(
                Redaction.carriesTokenShape("prefix \(shaped) suffix"),
                "'\(shaped)' should have matched a token shape"
            )
        }
    }

    /// The control that makes the assertion above mean something: an ordinary line does **not**
    /// match, so a scan that returned `true` for everything would fail here rather than reading as
    /// a very safe redaction.
    func testOrdinaryTextDoesNotMatchATokenShape() {
        for ordinary in [
            "reading changes from Drive, page 3 of 7",
            "the domain is disconnected",
            "name-0123456789abcdef",
            "1aBcDeFgHiJkLmNoPqRsTuVwXyZ012345",
            "/Users/someone/Library/Application Support/Scrim",
        ] {
            XCTAssertFalse(Redaction.carriesTokenShape(ordinary), ordinary)
        }
    }

    /// The honest limit, asserted rather than left implicit: a credential shaped like nothing on
    /// the list and never registered with the vault passes both mechanisms. The spec's Risks say
    /// exactly this, and a test that pretended otherwise would be the more dangerous artifact.
    func testAnUnregisteredCredentialOfAnUnlistedShapeIsNotCaught() {
        XCTAssertFalse(
            Redaction.carriesTokenShape("secret=hunter2"),
            """
            If this ever starts passing, the shape list grew — good, but the point stands: field \
            allowlisting is the primary mechanism (R8) and the shape scan is the weaker second \
            one. Nothing about this feature should rely on the scan alone.
            """
        )
    }

    // MARK: - Input builders

    private func input(
        logEntries: [DiagnosticsInput.LogEntryInput] = []
    ) throws -> DiagnosticsInput {
        DiagnosticsInput(
            collectedAt: Date(timeIntervalSince1970: 1_780_000_000),
            environment: DiagnosticsReport.Environment(
                appVersion: "2026.1.0",
                appBuild: "118",
                extensionVersion: "2026.1.0",
                extensionBuild: "118",
                osVersion: "26.6"
            ),
            verboseLogging: .off,
            logEntries: logEntries
        )
    }

    /// A report with a fixture secret in every free-text position a value can reach: a log
    /// message, an error message, a checklist detail, and a note. Plus the real file name AC5
    /// names and the Drive `fileId` A5 keeps.
    private func secretSoakedInput() throws -> DiagnosticsInput {
        var built = try input(logEntries: [
            DiagnosticsInput.LogEntryInput(
                timestamp: Date(timeIntervalSince1970: 1_780_000_001),
                subsystem: "scrim.fledgeling.app",
                category: "auth",
                level: "notice",
                message: "this line carries no credential"
            ),
            DiagnosticsInput.LogEntryInput(
                timestamp: Date(timeIntervalSince1970: 1_780_000_002),
                subsystem: "scrim.fledgeling.app",
                category: "auth",
                level: "error",
                message: "refresh failed for \(Fixtures.refreshToken)"
            ),
            DiagnosticsInput.LogEntryInput(
                timestamp: Date(timeIntervalSince1970: 1_780_000_003),
                subsystem: "scrim.fledgeling.app.fileprovider",
                category: "sync",
                level: "debug",
                message: "sent \(Fixtures.bearerHeader) upstream"
            ),
        ])

        built.checklist = [
            DiagnosticsInput.ChecklistRowInput(
                title: "Signed in to Google",
                state: "ok",
                detail: "expires in 58m"
            ),
            DiagnosticsInput.ChecklistRowInput(
                title: "Reading changes from Drive",
                state: "working",
                detail: "page 3 of 7, code \(Fixtures.authorizationCode)"
            ),
        ]
        built.notes = ["collected with \(Fixtures.authorizationHeader) in scope"]

        built.domains = [
            DiagnosticsInput.DomainInput(
                snapshot: DomainSnapshot(
                    identifier: try identifier("9E1D2C3B-4A59-4F60-8B71-2C3D4E5F6071"),
                    displayName: "luke@rhodes.gg"
                ),
                hasAccountRow: true,
                itemsEnumerated: 18_402,
                pinnedRoots: 3,
                pendingItems: 0,
                errors: [
                    DiagnosticsInput.ErrorInput(
                        errorClass: "transferFailed",
                        isFault: true,
                        errorCode: -1009,
                        fileId: "1aBcDeFgHiJkLmNoPqRsTuVwXyZ012345",
                        itemName: "Q3-forecast.xlsx",
                        occurrenceCount: 4,
                        message: "upload rejected using \(Fixtures.accessToken)"
                    )
                ],
                conflicts: [
                    DiagnosticsInput.ConflictInput(
                        localFileId: "1aBcDeFgHiJkLmNoPqRsTuVwXyZ012345",
                        localDisplayName: "Q3-forecast.xlsx",
                        remoteFileId: "1zYxWvUtSrQpOnMlKjIhGfEdCbA987654",
                        remoteDisplayName: "Q3-forecast (conflicted).xlsx",
                        resolution: "bothPresented"
                    )
                ],
                anchors: [
                    DiagnosticsInput.AnchorInput(
                        scope: "root",
                        isValid: true,
                        obtainedAt: Date(timeIntervalSince1970: 1_779_000_000)
                    )
                ]
            )
        ]
        return built
    }
}
