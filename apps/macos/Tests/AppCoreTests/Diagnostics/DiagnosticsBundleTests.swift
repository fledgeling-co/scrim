import XCTest

@testable import AppCore

/// R1–R4, AC1, AC2, AC5, AC7 and A1 — the file that leaves the machine.
final class DiagnosticsBundleTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("scrim-bundle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let collectedAt = Date(timeIntervalSince1970: 1_780_000_000)

    private func input(logEntries: [DiagnosticsInput.LogEntryInput] = []) throws -> DiagnosticsInput {
        let identifier = try XCTUnwrap(
            DomainIdentifier(rawValue: "9E1D2C3B-4A59-4F60-8B71-2C3D4E5F6071")
        )
        var built = DiagnosticsInput(
            collectedAt: collectedAt,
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
        built.domains = [
            DiagnosticsInput.DomainInput(
                snapshot: DomainSnapshot(identifier: identifier, displayName: "luke@rhodes.gg"),
                hasAccountRow: true,
                itemsEnumerated: 18_402,
                pinnedRoots: 3,
                conflicts: [
                    DiagnosticsInput.ConflictInput(
                        localFileId: "1aBcDeFgHiJkLmNoPqRsTuVwXyZ012345",
                        localDisplayName: "Q3-forecast.xlsx",
                        remoteFileId: "1zYxWvUtSrQpOnMlKjIhGfEdCbA987654",
                        remoteDisplayName: "Q3-forecast (conflicted).xlsx",
                        resolution: "bothPresented"
                    )
                ]
            )
        ]
        return built
    }

    private func extract(_ archive: URL) throws -> URL {
        let destination = directory.appendingPathComponent("extracted-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-q", archive.path, "-d", destination.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "the bundle is not a readable zip")
        return destination
    }

    private func everyFile(under root: URL) -> [URL] {
        var files: [URL] = []
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                !isDirectory.boolValue
            {
                files.append(url)
            }
        }
        return files
    }

    // MARK: - AC1 — one file, and nothing else survives

    func testItWritesExactlyOneZipCarryingAManifestAndLeavesNothingBehind() async throws {
        let staging = directory.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let chosenDirectory = directory.appendingPathComponent("chosen", isDirectory: true)
        try FileManager.default.createDirectory(at: chosenDirectory, withIntermediateDirectories: true)
        let chosen = chosenDirectory.appendingPathComponent("chosen.zip")

        let written = try await DiagnosticsBundle(stagingRoot: staging)
            .write(input: try input()) { _ in chosen }
        XCTAssertEqual(written, chosen)

        let extracted = try extract(written)
        let names = Set(everyFile(under: extracted).map(\.lastPathComponent))
        XCTAssertEqual(
            names,
            [DiagnosticsBundle.reportFileName, DiagnosticsBundle.manifestFileName]
        )

        // R2's second half, and AC1's diff: the staging root is empty again, and the chosen
        // directory gained the `.zip` and nothing else.
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: staging.path),
            [],
            "a staging directory or an intermediate archive survived the collection"
        )
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: chosenDirectory.path),
            ["chosen.zip"],
            "AC1 — the saved zip and nothing else was added where the user chose"
        )
    }

    /// R1 — the file name shape, asserted rather than assumed. A support engineer sorts a mailbox
    /// by it.
    func testTheSuggestedFileNameCarriesASortableTimestamp() {
        let name = DiagnosticsBundle.fileName(
            at: Date(timeIntervalSince1970: 1_780_000_000),
            timeZone: TimeZone(identifier: "UTC") ?? .current
        )
        XCTAssertEqual(name, "Scrim-diagnostics-20260528-202640.zip")
    }

    /// The user dismissing the panel is not a failure, and nothing is left on disk either way.
    func testACancelledSaveWritesNothingAndIsNotAnError() async throws {
        do {
            _ = try await DiagnosticsBundle().write(input: try input()) { _ in nil }
            XCTFail("a cancelled save must be distinguishable")
        } catch let error as DiagnosticsBundleError {
            XCTAssertEqual(error, .cancelled)
        }
    }

    // MARK: - AC2 — no network request

    /// AC2 — a `URLProtocol` that records every request the process issues through `URLSession`
    /// and fails it. The collection completes and records **zero**.
    ///
    /// This asserts the collection code path itself. A whole-machine capture cannot: on a live
    /// domain the extension, `fileproviderd` and token refresh all emit traffic of their own that
    /// no sniffer can attribute back to this function.
    func testCollectionIssuesNoNetworkRequest() async throws {
        RecordingURLProtocol.reset()
        URLProtocol.registerClass(RecordingURLProtocol.self)
        defer { URLProtocol.unregisterClass(RecordingURLProtocol.self) }

        _ = try await DiagnosticsBundle().write(input: try input()) { _ in
            self.directory.appendingPathComponent("chosen.zip")
        }
        XCTAssertEqual(RecordingURLProtocol.requestedURLs, [])

        // The positive control: the recorder *does* see a request, so "zero requests" means the
        // instrument was working rather than that it was never installed.
        let probe = URL(string: "https://example.invalid/probe")
        _ = try? await URLSession.shared.data(from: try XCTUnwrap(probe))
        XCTAssertEqual(RecordingURLProtocol.requestedURLs, ["https://example.invalid/probe"])
    }

    // MARK: - AC5 — names and content

    func testNoRealFileNameSurvivesIntoTheExtractedBundle() async throws {
        let chosen = directory.appendingPathComponent("chosen.zip")
        let written = try await DiagnosticsBundle().write(input: try input()) { _ in chosen }
        let extracted = try extract(written)

        var matchedAHashedName = false
        let pattern = try NSRegularExpression(pattern: "name-[0-9a-f]{16}")
        for file in everyFile(under: extracted) {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("Q3-forecast"), "\(file.lastPathComponent) leaked a name")
            if pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                matchedAHashedName = true
            }
        }
        XCTAssertTrue(matchedAHashedName, "AC5 requires at least one `name-<hex>` entry")
    }

    // MARK: - R4 / AC7 — system logs

    /// R4 — when the system scope throws, the bundle carries `system-logs-unavailable.txt` naming
    /// the reason and the command the user can run, **and collection still succeeds**.
    func testAnUnreadableSystemLogProducesAFileAndNotAFailure() async throws {
        let collector = DiagnosticsLogCollector(
            systemScope: ThrowingLogSource(),
            processScope: StubLogSource(entries: [
                DiagnosticsInput.LogEntryInput(
                    timestamp: self.collectedAt,
                    subsystem: "scrim.fledgeling.app",
                    category: "sync",
                    level: "notice",
                    message: "reading changes from Drive"
                )
            ])
        )
        let collection = collector.collect(since: collectedAt.addingTimeInterval(-86_400))

        let reason = try XCTUnwrap(collection.systemLogsUnavailable)
        XCTAssertTrue(reason.contains("administrator account"), reason)
        XCTAssertTrue(reason.contains("log show"), "R4 — the command the user can run")
        XCTAssertTrue(reason.contains("not a collection failure"), reason)
        XCTAssertEqual(collection.entries.count, 1, "Scrim's own entries still reach the bundle")

        let chosen = directory.appendingPathComponent("chosen.zip")
        let written = try await DiagnosticsBundle().write(
            input: try input(logEntries: collection.entries),
            systemLogsUnavailable: reason,
            to: { _ in chosen }
        )
        let names = Set(everyFile(under: try extract(written)).map(\.lastPathComponent))
        XCTAssertTrue(names.contains(DiagnosticsBundle.systemLogsUnavailableFileName))
    }

    /// The control for the branch above: a readable system scope produces **no** unavailable file,
    /// so the test is measuring the failure rather than always reporting one.
    func testAReadableSystemLogProducesNoUnavailableFile() {
        let collector = DiagnosticsLogCollector(
            systemScope: StubLogSource(entries: [
                DiagnosticsInput.LogEntryInput(
                    timestamp: collectedAt,
                    subsystem: "com.apple.FileProvider",
                    category: "d",
                    level: "notice",
                    message: "domain state changed"
                )
            ]),
            processScope: ThrowingLogSource()
        )
        let collection = collector.collect(since: collectedAt)
        XCTAssertNil(collection.systemLogsUnavailable)
        XCTAssertEqual(collection.entries.first?.subsystem, "com.apple.FileProvider")
    }

    /// AC7's second half — "as an admin, the bundle contains ≥1 entry whose subsystem is not
    /// Scrim's" — needs a real admin account, a populated system log store and a signed build.
    /// **Parked, not deleted**: the test stays present and named so the device checklist has a
    /// counterpart in the suite rather than only in a document.
    func testAdminSystemLogEntriesAreOnTheDeviceChecklist() throws {
        throw XCTSkip(
            """
            AC7's admin half requires an administrator account and a populated system log store. \
            `OSLogStore.local()` "requires permission from the system. The caller must be run by \
            an admin account" (Store.h:71), and a CI-less `swift test` run cannot assert what a \
            standard account cannot read. The non-admin half — the branch this Mac can reach — is \
            asserted by testAnUnreadableSystemLogProducesAFileAndNotAFailure.
            """
        )
    }

    // MARK: - A1 — the size cap

    func testLogsAreTruncatedOldestFirstToFitAndTheTruncationIsRecorded() throws {
        var built = try input()
        built.logEntries = (0..<40).map { index in
            DiagnosticsInput.LogEntryInput(
                timestamp: collectedAt.addingTimeInterval(TimeInterval(index)),
                subsystem: "scrim.fledgeling.app",
                category: "sync",
                level: "notice",
                // Spaces on purpose: an unbroken 200-character run would match the base64url token
                // shape and be dropped by the redaction, so the test would measure that instead.
                message: "entry \(index) " + String(repeating: "padding text ", count: 20)
            )
        }

        // A deliberately tiny limit, so the behaviour is measured rather than the 25 MB constant.
        let fitted = try DiagnosticsBundle.fitting(
            input: built,
            redaction: Redaction(vault: SecretVault()),
            limit: 4_000
        )
        XCTAssertGreaterThan(fitted.truncated, 0)
        XCTAssertLessThanOrEqual(fitted.data.count, 4_000)

        // Oldest-first: whatever survived is the newest end of the range.
        let surviving = fitted.report.logEntries.map(\.timestamp)
        if let earliest = surviving.min() {
            XCTAssertGreaterThan(earliest, collectedAt, "the oldest entries went first")
        }
        XCTAssertEqual(DiagnosticsBundle.maximumBytes, 25 * 1024 * 1024, "A1's cap")
    }

    /// The control: a report that already fits is not truncated, so the mechanism is not reporting
    /// truncation unconditionally.
    func testAReportThatFitsIsNotTruncated() throws {
        let fitted = try DiagnosticsBundle.fitting(
            input: try input(),
            redaction: Redaction(vault: SecretVault()),
            limit: DiagnosticsBundle.maximumBytes
        )
        XCTAssertEqual(fitted.truncated, 0)
    }

    // MARK: - R3 — the manifest

    func testTheManifestListsEveryOtherFileWithItsByteSize() async throws {
        let chosen = directory.appendingPathComponent("chosen.zip")
        let written = try await DiagnosticsBundle().write(input: try input()) { _ in chosen }
        let extracted = try extract(written)

        let manifestURL = try XCTUnwrap(
            everyFile(under: extracted).first { $0.lastPathComponent == DiagnosticsBundle.manifestFileName }
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(
            DiagnosticsManifest.self,
            from: try Data(contentsOf: manifestURL)
        )

        XCTAssertEqual(manifest.files.map(\.fileName), [DiagnosticsBundle.reportFileName])
        let reportURL = try XCTUnwrap(
            everyFile(under: extracted).first { $0.lastPathComponent == DiagnosticsBundle.reportFileName }
        )
        let actualSize = try Data(contentsOf: reportURL).count
        XCTAssertEqual(manifest.files.first?.byteSize, actualSize)
        XCTAssertFalse(manifest.truncated)
    }
}

// MARK: - Doubles

private struct StubLogSource: DiagnosticsLogSourcing {
    let entries: [DiagnosticsInput.LogEntryInput]
    func entries(since: Date, subsystems: [String]) throws -> [DiagnosticsInput.LogEntryInput] {
        entries
    }
}

private struct ThrowingLogSource: DiagnosticsLogSourcing {
    struct NotPermitted: Error, CustomStringConvertible {
        var description: String { "the caller is not an admin account" }
    }
    func entries(since: Date, subsystems: [String]) throws -> [DiagnosticsInput.LogEntryInput] {
        throw NotPermitted()
    }
}

/// AC2's instrument. Records every request `URLSession` is asked to make and fails it, so a
/// collection that reached the network would both be recorded and be unable to succeed quietly.
final class RecordingURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var urls: [String] = []

    static var requestedURLs: [String] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        urls = []
    }

    override class func canInit(with request: URLRequest) -> Bool {
        lock.lock()
        urls.append(request.url?.absoluteString ?? "<no url>")
        lock.unlock()
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        client?.urlProtocol(
            self,
            didFailWithError: NSError(domain: "RecordingURLProtocol", code: 1)
        )
    }

    override func stopLoading() {}
}
