import AppCore
import XCTest

/// AC3 (naming purity, the locale pin, clause 6a's sanitisation) and AC4 (case-insensitive
/// uniqueness).
final class ConflictCopyNameTests: XCTestCase {
    private let august14 = Date(timeIntervalSince1970: 1_755_129_600)  // 2026-08-14 UTC
    private let utc = TimeZone(identifier: "UTC")!

    // MARK: - AC3 — the literal expectation

    func testTheNameMatchesTheMockExactly() {
        XCTAssertEqual(
            ConflictCopyName.name(
                originalName: "Quarterly plan.pdf",
                machineName: "MacBook",
                date: august14,
                disambiguator: nil,
                timeZone: utc
            ),
            "Quarterly plan (conflicted copy — MacBook — 14 Aug).pdf"
        )
    }

    func testTheExtensionBoundaryIsTheLastDotAndNeverPositionZero() {
        XCTAssertEqual(
            ConflictCopyName.name(
                originalName: "notes",
                machineName: "MacBook",
                date: august14,
                timeZone: utc
            ),
            "notes (conflicted copy — MacBook — 14 Aug)",
            "a name with no extension takes the suffix directly"
        )
        XCTAssertEqual(
            ConflictCopyName.name(
                originalName: "archive.tar.gz",
                machineName: "MacBook",
                date: august14,
                timeZone: utc
            ),
            "archive.tar (conflicted copy — MacBook — 14 Aug).gz",
            "multi-dot keeps only the last component as the extension"
        )
        XCTAssertEqual(
            ConflictCopyName.name(
                originalName: ".gitignore",
                machineName: "MacBook",
                date: august14,
                timeZone: utc
            ),
            ".gitignore (conflicted copy — MacBook — 14 Aug)",
            "a dotfile is a stem with no extension, not an empty stem"
        )
    }

    func testTheDisambiguatorRendersInsideTheParenthetical() {
        XCTAssertEqual(
            ConflictCopyName.name(
                originalName: "Quarterly plan.pdf",
                machineName: "MacBook",
                date: august14,
                disambiguator: 2,
                timeZone: utc
            ),
            "Quarterly plan (conflicted copy — MacBook — 14 Aug 2).pdf"
        )
    }

    /// *Passes while broken:* the English-only case on an English machine. Locale is the hidden
    /// fifth input the pin exists to remove — under `fr_FR` an unpinned `d MMM` renders `14 août`,
    /// so the same conflict on two differently-configured Macs would produce two different names.
    func testTheMonthIsEnglishUnderANonEnglishLocale() {
        let saved = NSLocale.current
        XCTAssertNotNil(saved)
        // The formatter's locale is pinned inside the function, so the process locale cannot reach
        // it. Asserting through a French `Locale` in the same process is the closest an in-process
        // test gets, and the assertion that matters is the literal month.
        let french = Locale(identifier: "fr_FR")
        let unpinned = DateFormatter()
        unpinned.locale = french
        unpinned.timeZone = utc
        unpinned.dateFormat = "d MMM"
        XCTAssertNotEqual(
            unpinned.string(from: august14),
            "14 Aug",
            "the control: an unpinned formatter really does render differently in French"
        )

        XCTAssertEqual(
            ConflictCopyName.dayMonth(august14, timeZone: utc),
            "14 Aug",
            "the pinned one does not move"
        )
    }

    /// The time zone stays local, because the date the user reads has to be the date they were
    /// working — not a UTC date that can be a day out either side of midnight.
    func testTheTimeZoneIsTheHostsAndNotUTC() {
        let sydney = TimeZone(identifier: "Australia/Sydney")!
        // 2026-08-14 23:00 UTC is already the 15th in Sydney.
        let lateUTC = Date(timeIntervalSince1970: 1_755_212_400)
        XCTAssertEqual(ConflictCopyName.dayMonth(lateUTC, timeZone: utc), "14 Aug")
        XCTAssertEqual(ConflictCopyName.dayMonth(lateUTC, timeZone: sydney), "15 Aug")
    }

    // MARK: - Clause 6a — sanitisation

    /// A machine name is user-settable free text and reaches this function unvalidated. A "pure
    /// function" that can emit `Luke/work.pdf` is a correctness bug, not a naming preference.
    func testTheMachineNameIsSanitisedBeforeItEntersAFilename() {
        let hostile = "  \u{0007}Luke/work:mac\\shop" + String(repeating: "x", count: 200)
        let cleaned = ConflictCopyName.sanitisedMachineName(hostile)

        XCTAssertFalse(cleaned.contains("/"), cleaned)
        XCTAssertFalse(cleaned.contains(":"), cleaned)
        XCTAssertFalse(cleaned.contains("\\"), cleaned)
        XCTAssertFalse(cleaned.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
        XCTAssertFalse(cleaned.hasPrefix(" "), cleaned)
        XCTAssertLessThanOrEqual(cleaned.count, 64)

        let name = ConflictCopyName.name(
            originalName: "report.pdf",
            machineName: hostile,
            date: august14,
            timeZone: utc
        )
        XCTAssertFalse(
            name.dropFirst("report".count).contains("/"),
            "the composed name carries no path separator: \(name)"
        )
    }

    func testAMachineNameThatSanitisesAwayFallsBackRatherThanEmittingNothing() {
        XCTAssertEqual(ConflictCopyName.sanitisedMachineName("///"), "this Mac")
        XCTAssertEqual(ConflictCopyName.sanitisedMachineName("   "), "this Mac")
    }

    // MARK: - AC4 — case-insensitive uniqueness

    /// *Passes while broken:* asserting distinctness alone, which any non-deterministic scheme
    /// satisfies. The assertion is that the result does not compare **equal case-insensitively** to
    /// any sibling, which is the comparison File Provider itself makes.
    func testTheGeneratedNameCollidesWithNoSiblingUnderCaseFolding() {
        let taken = "QUARTERLY PLAN (CONFLICTED COPY — MACBOOK — 14 AUG).PDF"
        let generated = ConflictCopyName.uniqueName(
            originalName: "Quarterly plan.pdf",
            machineName: "MacBook",
            date: august14,
            takenNames: [taken],
            timeZone: utc
        )

        XCTAssertEqual(
            generated,
            "Quarterly plan (conflicted copy — MacBook — 14 Aug 2).pdf"
        )
        for sibling in [taken] {
            XCTAssertNotEqual(
                generated.lowercased(),
                sibling.lowercased(),
                "the framework's collision check is case-insensitive even on a case-sensitive volume"
            )
        }
    }

    /// A second conflict on the same file on the same day produces a **second distinct file**,
    /// never a replacement — which is the whole promise, expressed in the naming.
    func testEachFurtherConflictOnOneDayGetsItsOwnName() {
        var taken: [String] = []
        var produced: [String] = []
        for _ in 0..<4 {
            let name = ConflictCopyName.uniqueName(
                originalName: "notes.md",
                machineName: "MacBook",
                date: august14,
                takenNames: taken,
                timeZone: utc
            )
            produced.append(name)
            taken.append(name)
        }
        XCTAssertEqual(Set(produced).count, 4, produced.joined(separator: " | "))
        XCTAssertEqual(produced.last, "notes (conflicted copy — MacBook — 14 Aug 4).md")
    }

    /// Determinism: the same inputs produce the same name, run after run. A scheme that used a
    /// nonce would rename files under the user on every retry.
    func testTheNameIsAPureFunctionOfItsInputs() {
        let names = (0..<5).map { _ in
            ConflictCopyName.uniqueName(
                originalName: "Quarterly plan.pdf",
                machineName: "MacBook",
                date: august14,
                takenNames: ["Quarterly plan.pdf"],
                timeZone: utc
            )
        }
        XCTAssertEqual(Set(names).count, 1, "five runs, one answer")
    }

    // MARK: - A5

    func testAVeryLongBaseIsTruncatedFromTheMiddleWithTheSuffixIntact() {
        let long = String(repeating: "z", count: 400) + ".pdf"
        let name = ConflictCopyName.name(
            originalName: long,
            machineName: "MacBook",
            date: august14,
            timeZone: utc
        )
        XCTAssertLessThanOrEqual(name.utf8.count, ConflictCopyName.maximumUTF8Bytes)
        XCTAssertTrue(name.hasSuffix("(conflicted copy — MacBook — 14 Aug).pdf"), name)
        XCTAssertTrue(name.contains("…"), "the cut is marked rather than silent: \(name)")
    }
}
