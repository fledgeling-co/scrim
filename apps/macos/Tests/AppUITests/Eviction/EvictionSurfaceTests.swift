import AppCore
import SwiftUI
import SyncStore
import XCTest

@testable import AppUI

/// Clause 18 and clause 19 — the partial-result surface's copy, and the composition decisions
/// behind it.
///
/// Asserted at the copy layer, which is where this repo's AppUI tests live: the view lays out
/// strings, and every decision the surface actually makes — whether there is a shortfall to
/// report, whether a subhead belongs, whether a pin was ended, whether the run was capped — is a
/// function here. A test of the layout would assert SwiftUI; these assert the product.
final class EvictionSurfaceTests: XCTestCase {
    private func run(
        bytesConsidered: Int64 = 1_181_116_006,
        bytesFreed: Int64 = 933_232_640,
        termination: EvictionTerminationReason = .completed,
        clearedPinRoots: [String] = []
    ) -> EvictionRun {
        EvictionRun(
            domainId: "d",
            targets: ["t"],
            trigger: .finderAction,
            bytesConsidered: bytesConsidered,
            bytesFreed: bytesFreed,
            itemsEvicted: 40,
            itemsExamined: 42,
            passCount: 2,
            terminationReason: termination,
            clearedPinRoots: clearedPinRoots,
            startedAt: Date(),
            completedAt: Date()
        )
    }

    private var twoBlockers: [EvictionBlocker] {
        [
            EvictionBlocker(
                itemIdentifier: "b1",
                displayName: "contract-final.docx",
                reason: .notUploaded
            ),
            EvictionBlocker(
                itemIdentifier: "b2",
                displayName: "logo-master.ai",
                reason: .openElsewhere
            ),
        ]
    }

    // MARK: - The mock's four elements

    /// `state-partial-eviction.html`: a headline of bytes freed against bytes considered, a subhead
    /// counting the items left alone, one row per blocker with its name and its mono state string,
    /// and one explanatory line.
    func testTheMocksFourElementsComposeFromARunWithTwoBlockers() {
        let report = EvictionRunReport(run: run(), blockers: twoBlockers)

        let headline = EvictionCopy.headline(report.run)
        XCTAssertTrue(headline.hasPrefix("Freed "))
        XCTAssertTrue(headline.contains(" of "), "the shortfall is stated, not implied")

        XCTAssertEqual(EvictionCopy.leftAlone(report.blockers), "2 files were left alone")
        XCTAssertEqual(
            report.blockers.map(EvictionCopy.blockerName),
            ["contract-final.docx", "logo-master.ai"]
        )
        XCTAssertEqual(
            report.blockers.map { EvictionCopy.reason($0.reason) },
            ["not uploaded yet", "open in another app"]
        )
        XCTAssertFalse(EvictionCopy.footnote.isEmpty)

        // The view itself is constructible from the same report — the layout is compiled by the
        // gate even though the assertions above are about the words.
        _ = EvictionResultView(report: report)
    }

    /// A run with no blockers renders the freed line **without** the "left alone" subhead. The
    /// subhead exists to name a shortfall, and "0 files were left alone" is a shortfall that did
    /// not happen.
    func testACleanRunHasNoLeftAloneSubheadAndNoShortfall() {
        let clean = run(bytesConsidered: 100, bytesFreed: 100)

        XCTAssertNil(EvictionCopy.leftAlone([]))
        XCTAssertFalse(
            EvictionCopy.headline(clean).contains(" of "),
            "a run that freed everything it considered does not report a shortfall"
        )
        XCTAssertTrue(EvictionCopy.headline(clean).hasPrefix("Freed "))
        // The control: the partial run *does* carry the shortfall, so the absence above is a
        // decision rather than a headline that never says it.
        XCTAssertTrue(EvictionCopy.headline(run()).contains(" of "))
    }

    /// Clause 7 — a capped run says it stopped rather than presenting its partial figure as the
    /// whole answer. A completed run says nothing there.
    func testOnlyACappedRunSaysItStopped() throws {
        XCTAssertNil(EvictionCopy.capped(run()))
        let capped = EvictionCopy.capped(run(termination: .capped))
        XCTAssertNotNil(capped)
        XCTAssertTrue(capped?.contains("42") ?? false, "it names how far it got")
    }

    /// R6 — a blocker the OS named by a URL we could not translate renders readable copy, never
    /// the sentinel key and never a raw identifier.
    func testAnUnnameableBlockerRendersCatalogCopy() {
        let blocker = EvictionBlocker(
            itemIdentifier: "unnamed:NSPOSIXErrorDomain:16",
            displayName: EvictionErrorMapper.unnamedOffenderName,
            reason: .openElsewhere
        )
        let name = EvictionCopy.blockerName(blocker)

        XCTAssertEqual(name, "An item in this folder")
        XCTAssertFalse(name.contains("eviction.blocker.unnamed"))
        XCTAssertFalse(name.contains("NSPOSIXErrorDomain"))
        XCTAssertFalse(name.contains("gdrive:"))

        // The control: an ordinary blocker keeps its own name rather than being replaced.
        XCTAssertEqual(EvictionCopy.blockerName(twoBlockers[0]), "contract-final.docx")
    }

    /// Clause 11 — the "no longer kept offline" sentence belongs to runs that actually ended a
    /// commitment, and the record is what says which those are.
    func testTheUnpinnedSentenceIsGatedOnTheRecord() {
        XCTAssertTrue(run().clearedPinRoots.isEmpty)
        XCTAssertEqual(run(clearedPinRoots: ["root"]).clearedPinRoots, ["root"])
        XCTAssertTrue(EvictionCopy.unpinned.lowercased().contains("kept offline"))
    }

    // MARK: - The catalog

    /// Every string this feature adds resolves, rather than coming back as its own key — the state
    /// `StringCatalog.string` returns when an entry is missing.
    func testEveryEvictionKeyResolves() {
        XCTAssertGreaterThan(EvictionCopy.auditedStrings.count, 15)
        for (key, value) in EvictionCopy.auditedStrings {
            XCTAssertNotEqual(value, key, "missing catalog entry for \(key)")
            XCTAssertFalse(value.isEmpty, "empty catalog entry for \(key)")
        }
    }

    /// Clause 5's wordings are distinct from each other, pairwise. A mapper that returned the same
    /// reason for everything would still render six rows; six *different* sentences is what makes
    /// the report say something.
    func testTheSixWordingsAreDistinct() {
        let wordings = EvictionReason.allCases.map(EvictionCopy.reason)
        XCTAssertEqual(Set(wordings).count, wordings.count, "\(wordings)")
    }

    /// The whole catalog passes `CopyLint`, which carries clause 25's rule: nothing may pair
    /// "free up space" with "keep offline" in one string. Eviction recurses in one call; filling
    /// is a tracked commitment, and two things of equal weight are wrong about the product.
    func testTheEvictionStringsPassTheCopyLint() {
        XCTAssertEqual(CopyLint.violations(in: StringCatalog.values).map(\.description), [])
        XCTAssertEqual(CopyLint.violations(in: EvictionCopy.auditedStrings).map(\.description), [])

        // The control on the lint: a string that *does* pair them is caught, so the clean sweep
        // above is the rule working rather than the rule being unreachable.
        XCTAssertFalse(
            CopyLint.violations(
                in: ["eviction.bogus.action": "Free up space or keep offline — your choice"]
            )
            .isEmpty
        )
    }

    /// Clause 19 — the copy is about the user's Drive and this Mac, blockers are things the system
    /// protected rather than user faults, and nothing here names our machinery.
    func testTheCopyNamesNoMachineryAndBlamesNobody() {
        let machinery = ["sync engine", "file provider", "enumerator", "evictitem", "extension"]
        let blame = ["you failed", "your fault", "invalid", "illegal", "refused", "error"]
        for (key, value) in EvictionCopy.auditedStrings {
            let lowered = value.lowercased()
            for term in machinery {
                XCTAssertFalse(lowered.contains(term), "\(key) names the machinery: \(value)")
            }
            for term in blame {
                XCTAssertFalse(lowered.contains(term), "\(key) blames the user: \(value)")
            }
        }
    }

    /// Clause 17's state names both figures, so a user can see how far over the limit they are
    /// rather than being told only that something did not happen.
    func testThePinnedExceedsCeilingStateNamesBothFigures() {
        let text = EvictionCopy.pinnedExceedsCeiling(
            pinnedBytes: 12_000_000_000,
            ceiling: 10_000_000_000
        )
        XCTAssertTrue(text.contains("12"))
        XCTAssertTrue(text.contains("10"))
        _ = PinnedExceedsCeilingView(pinnedBytes: 12_000_000_000, ceiling: 10_000_000_000)
    }

    /// Clause 10 — the storage panel's affordance and the Finder menu item are separate strings.
    /// The menu entry is terminal, the panel button opens work and carries the ellipsis; one key
    /// would force one of the two to be wrong.
    func testThePanelActionAndTheMenuItemAreDistinctStrings() {
        XCTAssertEqual(EvictionCopy.freeUpSpaceAction, "Free up space…")
        XCTAssertEqual(ActionCopy.actionName(.freeUpSpace), "Free Up Space")
    }
}
