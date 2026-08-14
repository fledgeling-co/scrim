import Foundation
import XCTest

@testable import AppCore
@testable import SyncStore

/// **AC1, AC2, AC3 and AC6** — the resolver, which is the easy half of the feature and the half a
/// test can actually reach.
///
/// The suite is written against a specific way of being green while broken. A resolver that always
/// returns `keptOffline` passes a count-only assertion; one that returns both identifiers passes a
/// winner-only assertion; one that returns `[]` unconditionally passes AC6 outright. So the count
/// and the winner are separate assertions over the same cross-product, and AC6's positive controls
/// are the AC1/AC2 cases in this same file.
final class DecorationResolverTests: XCTestCase {
    private func badgeIdentifiers(_ input: DecorationInput) -> [String] {
        DecorationResolver.decorations(for: input).filter {
            ShippedDecorations.declaration(for: $0)?.category == .badge
        }
    }

    private func sharingIdentifiers(_ input: DecorationInput) -> [String] {
        DecorationResolver.decorations(for: input).filter {
            ShippedDecorations.declaration(for: $0)?.category == .sharing
        }
    }

    // MARK: - AC1

    func testAPinnedItemWithNoErrorIsExactlyKeptOffline() {
        let decorations = DecorationResolver.decorations(for: DecorationInput(isPinned: true))
        XCTAssertEqual(decorations, [ShippedDecorations.keptOffline.identifier])
    }

    // MARK: - AC2 — the cross-product, twice

    /// Every cell of pinned × {no cause, each of the three causes} × {shared, not shared}, plus
    /// the rows the review found uncovered: **unpinned** × each cause must still badge.
    private func attentionCrossProduct() -> [(input: DecorationInput, expected: String?)] {
        var cells: [(DecorationInput, String?)] = []
        for pinned in [true, false] {
            for shared in [true, false] {
                for cause in [AttentionCause?.none] + AttentionCause.allCases.map(Optional.some) {
                    let input = DecorationInput(
                        isPinned: pinned,
                        attention: cause,
                        isSharedByMe: shared
                    )
                    let expected: String? =
                        cause != nil
                        ? ShippedDecorations.needsAttention.identifier
                        : (pinned ? ShippedDecorations.keptOffline.identifier : nil)
                    cells.append((input, expected))
                }
            }
        }
        return cells.map { (input: $0.0, expected: $0.1) }
    }

    /// AC2(a) — at most one `Badge` in every cell. On its own this is green on a resolver that
    /// returns the wrong winner, which is why (b) exists.
    func testAtMostOneBadgeIdentifierInEveryCell() {
        for cell in attentionCrossProduct() {
            let badges = badgeIdentifiers(cell.input)
            XCTAssertLessThanOrEqual(
                badges.count,
                1,
                """
                only the first Badge decoration is displayed, so more than one is the system \
                choosing for us: \(cell.input) produced \(badges)
                """
            )
            XCTAssertEqual(
                badges.count,
                cell.expected == nil ? 0 : 1,
                "\(cell.input) should carry \(cell.expected == nil ? "no" : "one") badge"
            )
        }
    }

    /// AC2(b) — and it is the *right* winner. On its own this is green on a resolver that returns
    /// both identifiers with needs-attention first.
    func testTheSingleBadgeIsTheRightOneInEveryCell() {
        for cell in attentionCrossProduct() {
            XCTAssertEqual(
                badgeIdentifiers(cell.input).first,
                cell.expected,
                "\(cell.input) resolved to the wrong badge"
            )
        }
    }

    /// The precedence rule in isolation, so a regression names itself rather than arriving as one
    /// of 48 cross-product failures.
    func testNeedsAttentionDisplacesKeptOfflineAndNotTheOtherWayRound() {
        for cause in AttentionCause.allCases {
            let pinnedAndFailing = DecorationInput(isPinned: true, attention: cause)
            XCTAssertEqual(
                badgeIdentifiers(pinnedAndFailing),
                [ShippedDecorations.needsAttention.identifier],
                "a pinned item that is failing shows the failure (clause 6)"
            )
        }
    }

    // MARK: - AC4 / clause 7 — two categories at once

    func testASharedPinnedItemCarriesOneBadgeAndTheSharingIdentifier() throws {
        try XCTSkipUnless(
            ShippedDecorations.all.contains { $0.category == .sharing },
            "clause 12's fallback cut the Sharing decoration; nothing to assert"
        )
        let input = DecorationInput(isPinned: true, isSharedByMe: true)
        XCTAssertEqual(badgeIdentifiers(input), [ShippedDecorations.keptOffline.identifier])
        XCTAssertEqual(sharingIdentifiers(input), [ShippedDecorations.shared.identifier])
        XCTAssertEqual(
            Set(DecorationResolver.decorations(for: input).compactMap {
                ShippedDecorations.declaration(for: $0)?.category
            }),
            [.badge, .sharing],
            "two identifiers in two distinct categories (clause 7)"
        )
    }

    /// A3 — shared *by* me, never shared *with* me. The resolver only ever sees the conjunction,
    /// so this is asserted where the conjunction is formed, in `DecorationSourceTests`; here the
    /// half that belongs to the resolver: `isSharedByMe` alone decides it, independent of the pin
    /// and of any cause.
    func testSharingIsIndependentOfEveryBadgeInput() {
        for pinned in [true, false] {
            for cause in [AttentionCause?.none] + AttentionCause.allCases.map(Optional.some) {
                let shared = DecorationInput(
                    isPinned: pinned,
                    attention: cause,
                    isSharedByMe: true
                )
                XCTAssertEqual(sharingIdentifiers(shared), [ShippedDecorations.shared.identifier])
                let notShared = DecorationInput(isPinned: pinned, attention: cause)
                XCTAssertEqual(sharingIdentifiers(notShared), [])
            }
        }
    }

    // MARK: - AC3 — the causes the resolver declines

    /// Scoped honestly: this proves the resolver **invents** nothing from a cause it can see. It
    /// does not guard R3. A classifier that has already mislabelled a 403 as Drive-quota hands
    /// this function a cause it is correct to badge, and this test passes while the Drive turns
    /// red. That guard lives at the classifier boundary and SCR-0018 owes it.
    func testTransientAndNormalOperationProduceNoBadge() {
        let declined: [ErrorClass] = [.rateLimited, .automaticallyEvicted, .offline]
        for errorClass in declined {
            XCTAssertNil(
                AttentionCause.from(errorClass: errorClass),
                "\(errorClass) is normal operation, not a fault (DESIGN.md, clause 8)"
            )
            let input = DecorationInput(
                isPinned: true,
                attention: AttentionCause.from(errorClass: errorClass)
            )
            XCTAssertEqual(
                badgeIdentifiers(input),
                [ShippedDecorations.keptOffline.identifier],
                "a pinned item under \(errorClass) keeps its kept-offline badge"
            )
        }
    }

    /// The mapping is total and lossy, and both halves matter. The exhaustive switch means a new
    /// `ErrorClass` case cannot compile without a decision here; this pins the decisions taken.
    func testTheErrorClassMappingIsExactlyTheTwoClause8Causes() {
        var mapped: [ErrorClass: AttentionCause] = [:]
        for errorClass in ErrorClass.allCases {
            if let cause = AttentionCause.from(errorClass: errorClass) { mapped[errorClass] = cause }
        }
        XCTAssertEqual(
            mapped,
            [.driveQuotaExceeded: .driveFull, .diskFull: .diskExhausted],
            """
            exactly two durable error classes badge: the user's Google storage and this Mac's disk. \
            `authenticationFailed` is account-level and would badge the whole domain at once; \
            the rest are either normal operation or not actionable on the item itself.

            This pinned `.quotaPaused` until SCR-0018 merged. That was correct when written — it was \
            then the only class that meant anything about Drive quota — and became wrong the moment \
            `.driveQuotaExceeded` existed, because `quotaPaused` is grouped with `rateLimited` and \
            `offline` under the system working as designed, and badging it is what DESIGN.md forbids.
            """
        )
    }

    /// `isFault` is the wrong gate for a badge, and the difference is not cosmetic: a fault can be
    /// real and still not belong on one item, and a non-fault must never badge at all.
    ///
    /// The divergence used to be shown the other way round — a non-fault (`quotaPaused`) that
    /// badged anyway. It no longer does, because `.driveQuotaExceeded` arrived and is the honest
    /// class for Drive being full. What remains is the half that still demonstrates the point:
    /// `transferFailed` is a genuine fault and deliberately does not badge, because clause 8's set
    /// is the conditions a user can act on **by looking at that file**.
    func testTheBadgeSetIsNotTheFaultSet() {
        XCTAssertTrue(ErrorClass.transferFailed.isFault)
        XCTAssertNil(
            AttentionCause.from(errorClass: .transferFailed),
            "a fault that is not actionable on the item must not badge it"
        )
        XCTAssertFalse(
            ErrorClass.quotaPaused.isFault,
            "quotaPaused is normal operation; if it ever becomes a fault the line below changes too"
        )
        XCTAssertNil(
            AttentionCause.from(errorClass: .quotaPaused),
            "a non-fault must not badge — DESIGN.md: presenting it as an error generates support "
                + "load for a system that is working"
        )
        XCTAssertTrue(ErrorClass.driveQuotaExceeded.isFault)
        XCTAssertEqual(AttentionCause.from(errorClass: .driveQuotaExceeded), .driveFull)
    }

    // MARK: - AC6 — the empty case, and the alphabet

    /// Clause 5 as something a test can reach. Positive controls for this are the AC1/AC2 tests
    /// above: a resolver returning `[]` unconditionally passes this and fails those.
    func testUploadAndMaterializationStateNeverProduceADecoration() {
        for uploading in [true, false] {
            for uploaded in [true, false] {
                for materialized in [true, false] {
                    let input = DecorationInput(
                        isPinned: false,
                        attention: nil,
                        isSharedByMe: false,
                        isUploading: uploading,
                        isUploaded: uploaded,
                        isMaterialized: materialized
                    )
                    XCTAssertEqual(
                        DecorationResolver.decorations(for: input),
                        [],
                        """
                        the one Badge slot is kept for a state the system does not already draw \
                        (clause 5): \(input) must decorate nothing
                        """
                    )
                }
            }
        }
    }

    /// Materialized is not pinned. The two are confused often enough that clause 10 says so
    /// explicitly — macOS may evict a materialized item at any moment, and a badge that followed
    /// the cache would promise something we do not control.
    func testMaterializationAloneIsNotKeptOffline() {
        XCTAssertEqual(DecorationResolver.decorations(for: DecorationInput(isMaterialized: true)), [])
        XCTAssertEqual(
            DecorationResolver.decorations(for: DecorationInput(isPinned: true, isMaterialized: false)),
            [ShippedDecorations.keptOffline.identifier],
            "the pin is the promise; the local bytes are a cache"
        )
    }

    /// AC6's static half: the resolver's alphabet is the shipped declaration's, exactly. Read from
    /// the plist rather than from `ShippedDecorations`, so this is a check against the bundle and
    /// not two Swift constants agreeing with each other.
    func testTheResolversEmittableSetIsTheShippedIdentifierSet() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Signing/Info-Extension.plist")
        let plist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
                as? [String: Any]
        )
        let entries = try XCTUnwrap(
            (plist["NSExtension"] as? [String: Any])?["NSFileProviderDecorations"]
                as? [[String: Any]]
        )
        XCTAssertEqual(
            DecorationResolver.emittableIdentifiers,
            Set(entries.compactMap { $0["Identifier"] as? String }),
            "an identifier the resolver emits and the bundle does not declare draws nothing"
        )
    }

    /// The emittable set has to be reachable, not merely declared — a constant listing three
    /// identifiers the resolver can never actually return would pass the assertion above.
    func testEveryEmittableIdentifierIsReachableFromSomeInput() {
        var seen = Set<String>()
        for pinned in [true, false] {
            for shared in [true, false] {
                for cause in [AttentionCause?.none] + AttentionCause.allCases.map(Optional.some) {
                    seen.formUnion(
                        DecorationResolver.decorations(
                            for: DecorationInput(
                                isPinned: pinned,
                                attention: cause,
                                isSharedByMe: shared
                            )
                        )
                    )
                }
            }
        }
        XCTAssertEqual(seen, DecorationResolver.emittableIdentifiers)
    }
}
