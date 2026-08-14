import XCTest

@testable import AppCore

/// R13–R15, AC10 — the toggle expires from **stored state**, not from a timer.
///
/// The relaunch is simulated by building a second `VerboseLogging` over the same directory: the
/// only thing that crosses the boundary is the file, which is exactly what has to be true for the
/// extension process — a different process entirely — to agree with the app about whether verbose
/// logging is on.
final class VerboseLoggingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("scrim-verbose-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func logging() -> VerboseLogging {
        VerboseLogging(store: SharedVerboseLoggingStore(directory: directory))
    }

    private let start = Date(timeIntervalSince1970: 1_780_000_000)

    func testItIsOffBeforeAnyoneTurnsItOn() {
        XCTAssertFalse(logging().isEnabled(at: start))
        XCTAssertNil(logging().window(at: start).expiresAt)
    }

    /// R14 — enabling sets expiry to now + 24 h.
    func testEnablingSetsATwentyFourHourExpiry() throws {
        let window = try logging().enable(at: start)
        XCTAssertEqual(window.expiresAt, start.addingTimeInterval(24 * 60 * 60))
        XCTAssertEqual(VerboseLogging.duration, 24 * 60 * 60)
    }

    /// AC10 — enable, advance the clock past expiry, relaunch both processes: the toggle reads
    /// off. "Relaunch" here is a second reader over the same directory, which is the strongest
    /// form of the claim available without two processes.
    func testItReadsOffAfterExpiryAcrossASimulatedRelaunch() throws {
        try logging().enable(at: start)

        let duringWindow = start.addingTimeInterval(60 * 60)
        XCTAssertTrue(logging().isEnabled(at: duringWindow), "one hour in, it is still on")

        let afterWindow = start.addingTimeInterval(24 * 60 * 60 + 1)
        // A fresh instance: nothing in memory carried over, and there is no timer to fire.
        let afterRelaunch = logging()
        XCTAssertFalse(afterRelaunch.isEnabled(at: afterWindow))
        XCTAssertNil(
            afterRelaunch.window(at: afterWindow).expiresAt,
            "an expired window reads as off, not as on-with-a-past-date"
        )
    }

    /// The second reader is a *different* object over the same file, which is the property both
    /// processes depend on. A window that only existed in the instance that set it would pass a
    /// single-instance test and fail in the extension.
    func testASecondReaderSeesTheWindowTheFirstOneWrote() throws {
        try logging().enable(at: start)
        let second = VerboseLogging(store: SharedVerboseLoggingStore(directory: directory))
        XCTAssertTrue(second.isEnabled(at: start.addingTimeInterval(60)))
    }

    func testDisablingTurnsItOffImmediately() throws {
        try logging().enable(at: start)
        try logging().disable()
        XCTAssertFalse(logging().isEnabled(at: start.addingTimeInterval(60)))
    }

    /// R15 — the UI shows remaining time while on, and nothing once it has lapsed.
    func testRemainingTimeIsReportedWhileOnAndNilAfterwards() throws {
        let window = try logging().enable(at: start)
        XCTAssertEqual(window.remaining(at: start), 24 * 60 * 60)
        XCTAssertEqual(window.remaining(at: start.addingTimeInterval(23 * 60 * 60)), 60 * 60)
        XCTAssertNil(window.remaining(at: start.addingTimeInterval(24 * 60 * 60)))
        XCTAssertNil(VerboseLoggingWindow.off.remaining(at: start))
    }

    /// The expiry is a boundary, and a boundary deserves its own assertion: exactly at the expiry
    /// instant it is off, because `now < expiresAt` is what the read tests.
    func testTheExpiryInstantItselfReadsAsOff() throws {
        let window = try logging().enable(at: start)
        let expiry = try XCTUnwrap(window.expiresAt)
        XCTAssertTrue(window.isActive(at: expiry.addingTimeInterval(-1)))
        XCTAssertFalse(window.isActive(at: expiry))
    }

    /// A corrupt or truncated file reads as off rather than throwing. The alternative is a process
    /// that will not start because a diagnostics preference could not be parsed.
    func testAnUnreadableFileReadsAsOff() throws {
        try Data("not json".utf8).write(
            to: directory.appendingPathComponent(SharedVerboseLoggingStore.fileName)
        )
        XCTAssertFalse(logging().isEnabled(at: start))
    }
}
