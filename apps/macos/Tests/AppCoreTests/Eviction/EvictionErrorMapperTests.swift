import Foundation
import SyncStore

#if canImport(FileProvider)
    import FileProvider
#endif
import XCTest

@testable import AppCore

/// AC1 and AC2 — the unwrap and the table.
///
/// This is the one place the system's report becomes ours, and every number produced later is
/// assembled around its output, which is why it is tested first and on its own.
final class EvictionErrorMapperTests: XCTestCase {
    private let naming = EvictionErrorMapper.Naming(fileId: { _ in nil }, displayName: { _ in nil })

    // MARK: - The codes are the framework's, not ours

    /// The mapper spells the framework's codes as integers so clause 5's table is legible beside
    /// them. That is only safe if they are the same integers, and the compiler — not the header —
    /// is the authority: `didEnumerateSearchResults:` reads fine in a header and is `obsoleted` to
    /// the compiler, so this project does not take a header's word for anything.
    func testTheSpelledCodesEqualTheFrameworksOwn() {
        #if canImport(FileProvider)
            XCTAssertEqual(
                EvictionErrorMapper.Code.nonEvictableChildren,
                NSFileProviderError.Code.nonEvictableChildren.rawValue
            )
            XCTAssertEqual(
                EvictionErrorMapper.Code.unsyncedEdits,
                NSFileProviderError.Code.unsyncedEdits.rawValue
            )
            XCTAssertEqual(
                EvictionErrorMapper.Code.nonEvictable,
                NSFileProviderError.Code.nonEvictable.rawValue
            )
            XCTAssertEqual(EvictionErrorMapper.fileProviderDomain, NSFileProviderErrorDomain)
        #endif
        XCTAssertEqual(EvictionErrorMapper.Code.writeNoPermission, NSFileWriteNoPermissionError)
        XCTAssertEqual(EvictionErrorMapper.Code.busy, Int(EBUSY))
        XCTAssertEqual(EvictionErrorMapper.Code.tooManyLinks, Int(EMLINK))
    }

    // MARK: - AC1

    /// **The unwrap is the criterion.** A directory fails with `nonEvictableChildren` carrying
    /// underlying errors for C1 and C2; the report must name those two and not the directory.
    ///
    /// *Passes while broken:* any assertion of the form `blockers.count > 0`, which a single
    /// parent-named blocker satisfies. So the identifiers are asserted exactly, and C's absence
    /// is asserted separately.
    func testADirectoryFailureIsReportedAsOneBlockerPerOffendingDescendant() {
        let c1 = EvictionFixtures.url("C1.key")
        let c2 = EvictionFixtures.url("C2.ai")
        let error = EvictionFixtures.nonEvictableChildren([
            EvictionFixtures.offender(
                url: c1,
                domain: EvictionErrorMapper.fileProviderDomain,
                code: EvictionErrorMapper.Code.unsyncedEdits
            ),
            EvictionFixtures.offender(
                url: c2,
                domain: NSPOSIXErrorDomain,
                code: EvictionErrorMapper.Code.busy
            ),
        ])

        let blockers = EvictionErrorMapper.blockers(
            from: error,
            target: "C",
            targetDisplayName: "Contracts",
            naming: EvictionErrorMapper.Naming(
                fileId: { [c1: "c1", c2: "c2"][$0] },
                displayName: { ["c1": "contract-final.docx", "c2": "logo-master.ai"][$0] }
            )
        )

        XCTAssertEqual(blockers.map(\.itemIdentifier), ["c1", "c2"])
        XCTAssertFalse(
            blockers.contains { $0.itemIdentifier == "C" },
            "the parent is never a blocker — clause 4 names the descendants"
        )
        XCTAssertEqual(
            blockers.map(\.displayName),
            ["contract-final.docx", "logo-master.ai"]
        )
        XCTAssertEqual(blockers.map(\.reason), [.notUploaded, .openElsewhere])
    }

    /// `nonEvictableChildren` is not an `EvictionReason` case at all, so this cannot regress by a
    /// mapper forgetting a rule — but the assertion is here because clause 4's ban is what a
    /// reader checks, and a structural guarantee nobody states reads as an accident.
    func testNonEvictableChildrenNeverAppearsAsAReason() {
        let error = EvictionFixtures.nonEvictableChildren([
            EvictionFixtures.offender(
                url: EvictionFixtures.url("x"),
                domain: EvictionErrorMapper.fileProviderDomain,
                code: EvictionErrorMapper.Code.nonEvictable
            )
        ])
        let blockers = EvictionErrorMapper.blockers(
            from: error,
            target: "C",
            targetDisplayName: "Contracts",
            naming: naming
        )
        XCTAssertEqual(blockers.map(\.reason), [.keptOffline])
        for reason in EvictionReason.allCases {
            XCTAssertNotEqual(
                reason.rawValue,
                "nonEvictableChildren",
                "the taxonomy must not be able to spell it"
            )
        }
    }

    // MARK: - AC2

    /// Six cases: the five named codes plus one outside the set. Then a **pairwise inequality**
    /// sweep over all six reason codes and all six wordings.
    ///
    /// *Passes while broken:* a mapper returning `unknown` for everything satisfies six non-nil
    /// assertions, which is why the distinctness sweep is the second half rather than an extra.
    func testTheTableMapsEachCodeToADistinctReasonAndRetryability() {
        let cases: [(NSError, EvictionReason, Bool)] = [
            (
                NSError(
                    domain: EvictionErrorMapper.fileProviderDomain,
                    code: EvictionErrorMapper.Code.unsyncedEdits
                ), .notUploaded, true
            ),
            (
                NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError),
                .localChanges, true
            ),
            (
                NSError(
                    domain: EvictionErrorMapper.fileProviderDomain,
                    code: EvictionErrorMapper.Code.nonEvictable
                ), .keptOffline, false
            ),
            (NSError(domain: NSPOSIXErrorDomain, code: Int(EBUSY)), .openElsewhere, true),
            (NSError(domain: NSPOSIXErrorDomain, code: Int(EMLINK)), .hardLinked, false),
            (NSError(domain: "com.example.weird", code: 99), .unknown, true),
        ]

        for (error, expected, retryable) in cases {
            let blockers = EvictionErrorMapper.blockers(
                from: error,
                target: "t",
                targetDisplayName: "target.bin",
                naming: naming
            )
            XCTAssertEqual(blockers.count, 1, "\(error.domain)/\(error.code)")
            XCTAssertEqual(blockers[0].reason, expected)
            XCTAssertEqual(blockers[0].isRetryable, retryable)
            // Clause 6 — the raw domain and code survive whatever the mapped reason is, which is
            // the only record of what happened when the reason is `unknown`.
            XCTAssertEqual(blockers[0].rawErrorDomain, error.domain)
            XCTAssertEqual(blockers[0].rawErrorCode, error.code)
        }

        // Distinctness, pairwise, over reason codes and over the wordings they key.
        let reasons = EvictionReason.allCases
        XCTAssertEqual(Set(reasons.map(\.rawValue)).count, reasons.count)
        XCTAssertEqual(Set(reasons.map(\.wordingKey)).count, reasons.count)
    }

    /// Clause 6 — an unrecognised code is never dropped and never collapsed into a neighbour.
    func testAnUnrecognisedCodeStillNamesTheItem() {
        let blockers = EvictionErrorMapper.blockers(
            from: NSError(domain: "com.example.weird", code: 4_242),
            target: "t",
            targetDisplayName: "budget.numbers",
            naming: naming
        )
        XCTAssertEqual(blockers.map(\.displayName), ["budget.numbers"])
        XCTAssertEqual(blockers[0].rawErrorCode, 4_242)
    }

    // MARK: - R6

    /// A URL the resolver cannot translate still yields a blocker, named by the URL's last path
    /// component — and the rendered identifier is never a raw `gdrive:` string.
    func testAnUntranslatableURLKeepsItsFilenameAndNeverShowsARawIdentifier() {
        let orphan = EvictionFixtures.url("quarterly-notes.pages")
        let error = EvictionFixtures.nonEvictableChildren([
            EvictionFixtures.offender(
                url: orphan,
                domain: NSPOSIXErrorDomain,
                code: Int(EMLINK)
            )
        ])
        let blockers = EvictionErrorMapper.blockers(
            from: error,
            target: "C",
            targetDisplayName: "Contracts",
            naming: naming
        )
        XCTAssertEqual(blockers.count, 1)
        XCTAssertEqual(blockers[0].displayName, "quarterly-notes.pages")
        XCTAssertFalse(blockers[0].displayName.contains("gdrive:"))
        XCTAssertEqual(blockers[0].reason, .hardLinked)
    }

    /// A translated URL whose `fileId` has no row in our store keeps the filename too — the store
    /// can be behind the filesystem, and a blocker with no name is not constructible.
    func testATranslatedIdentifierWithNoRowKeepsTheFilename() {
        let url = EvictionFixtures.url("orphan.bin")
        let error = EvictionFixtures.nonEvictableChildren([
            EvictionFixtures.offender(
                url: url,
                domain: NSPOSIXErrorDomain,
                code: Int(EBUSY)
            )
        ])
        let blockers = EvictionErrorMapper.blockers(
            from: error,
            target: "C",
            targetDisplayName: "Contracts",
            naming: EvictionErrorMapper.Naming(
                fileId: { _ in "ghost" },
                displayName: { _ in nil }
            )
        )
        XCTAssertEqual(blockers[0].itemIdentifier, "ghost")
        XCTAssertEqual(blockers[0].displayName, "orphan.bin")
    }

    /// Q3 — a directory failure that names nobody yields **one** `unknown` blocker on the
    /// directory, never zero. A run that reported a failure and no blockers would tell the user
    /// nothing was in the way.
    func testAnEmptyUnderlyingListYieldsOneUnknownBlockerOnTheDirectory() {
        let blockers = EvictionErrorMapper.blockers(
            from: EvictionFixtures.nonEvictableChildren([]),
            target: "C",
            targetDisplayName: "Contracts",
            naming: naming
        )
        XCTAssertEqual(blockers.count, 1)
        XCTAssertEqual(blockers[0].itemIdentifier, "C")
        XCTAssertEqual(blockers[0].displayName, "Contracts")
        XCTAssertEqual(blockers[0].reason, .unknown)
    }

    /// An underlying error carrying no `NSURLErrorKey` is still reported. The header says every
    /// one carries it; where the runtime disagrees, dropping the blocker would be an item the
    /// report says nothing about.
    func testAnOffenderWithNoURLIsStillReported() {
        let blockers = EvictionErrorMapper.blockers(
            from: EvictionFixtures.nonEvictableChildren([
                NSError(domain: NSPOSIXErrorDomain, code: Int(EBUSY))
            ]),
            target: "C",
            targetDisplayName: "Contracts",
            naming: naming
        )
        XCTAssertEqual(blockers.count, 1)
        XCTAssertEqual(blockers[0].reason, .openElsewhere)
        XCTAssertEqual(blockers[0].displayName, EvictionErrorMapper.unnamedOffenderName)
    }
}
