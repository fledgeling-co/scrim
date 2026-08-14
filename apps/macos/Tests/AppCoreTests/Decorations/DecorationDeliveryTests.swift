import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// **The criterion AC7 actually measures.**
///
/// AC7 is a manual, device-gated gate — "the badge appears in Finder within 30 seconds" needs a
/// live domain and a human looking at a window, and there is no scripted Finder-render harness.
/// What is testable here is the thing AC7 would fail on first, and the thing a correct resolver
/// cannot fix: whether a decoration change has any route to the UI at all.
///
/// It does not, unless the item is in the working set. Per-container signalling is discarded by
/// the system on a replicated extension, `contentVersion` must not move (the system would
/// re-download the file to redraw a badge) and `metadataVersion` derives from Drive fields that a
/// local pin or a local error does not touch. So membership is the whole delivery mechanism, and
/// these tests are about membership.
final class DecorationDeliveryTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private let domainId = EnumerationFixtures.domainId

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try EnumerationFixtures.makeStore()
        store = made.store
        directory = made.directory
    }

    override func tearDownWithError() throws {
        store?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
        store = nil
        directory = nil
        try super.tearDownWithError()
    }

    private func seedItem(
        _ fileId: String,
        isShared: Bool = false,
        isOwnedByMe: Bool = true,
        isMaterialized: Bool = false
    ) throws {
        try store.upsertItems([
            Item(
                fileId: fileId,
                domainId: domainId,
                parentId: "root",
                name: "\(fileId).bin",
                mimeType: DriveMimeType.binary,
                contentVersion: "aa",
                metadataVersion: "bb",
                isShared: isShared,
                isOwnedByMe: isOwnedByMe,
                isMaterialized: isMaterialized
            )
        ])
    }

    // MARK: - The hole this feature exists to close

    /// The row the plan found and no acceptance criterion could see: an item carrying `ENOSPC`
    /// that is neither pinned, uploading nor conflicted. Its badge is correct and, without an
    /// `attention` reason, nobody would ever have seen it.
    func testAnUnpinnedUnmaterializedItemWithAnErrorBecomesAWorkingSetMember() async throws {
        try seedItem("lonely")
        _ = try store.recordError(
            domainId: domainId,
            errorClass: .diskFull,
            fileId: "lonely",
            message: "no space left on device"
        )

        // The precondition is the point: nothing else puts this item in the working set.
        XCTAssertEqual(
            try store.workingSetReasons(domainId: domainId, fileId: "lonely"),
            [],
            "the item must start with no membership reason, or this proves nothing"
        )

        let signalling = RecordingSignalling()
        let attention = AttentionWorkingSet(
            domainId: domainId,
            store: store,
            signalling: signalling
        )
        let outcome = try await attention.reconcile(fileIds: ["lonely"])

        XCTAssertEqual(outcome.granted, ["lonely"])
        XCTAssertEqual(
            try store.workingSetReasons(domainId: domainId, fileId: "lonely"),
            [.attention]
        )
        XCTAssertTrue(outcome.didSignal)
    }

    /// Clearing the condition removes **this feature's** reason and no other. The removal rule is
    /// "remove when no reason remains", so an item that is also materialized stays a member — the
    /// alternative would drop a pinned or materialized item out of sync range to un-draw a badge.
    func testClearingTheErrorRemovesOnlyTheAttentionReason() async throws {
        try seedItem("shared-reasons", isMaterialized: true)
        try store.addWorkingSetReason(
            domainId: domainId,
            fileId: "shared-reasons",
            reason: .materialized
        )
        _ = try store.recordError(
            domainId: domainId,
            errorClass: .driveQuotaExceeded,
            fileId: "shared-reasons",
            message: "Drive is full"
        )

        let signalling = RecordingSignalling()
        let attention = AttentionWorkingSet(
            domainId: domainId,
            store: store,
            signalling: signalling
        )
        _ = try await attention.reconcile(fileIds: ["shared-reasons"])
        XCTAssertEqual(
            try store.workingSetReasons(domainId: domainId, fileId: "shared-reasons"),
            [.materialized, .attention]
        )

        try store.clearError(domainId: domainId, errorClass: .driveQuotaExceeded, fileId: "shared-reasons")
        let cleared = try await attention.reconcile(fileIds: ["shared-reasons"])

        XCTAssertEqual(cleared.cleared, ["shared-reasons"])
        XCTAssertEqual(
            try store.workingSetReasons(domainId: domainId, fileId: "shared-reasons"),
            [.materialized],
            "the materialized reason belongs to SCR-0005 and must survive"
        )
    }

    /// Clause 9 — needs-attention clears when the condition clears, with no user action on the
    /// badge itself. Asserted end to end on the resolved array rather than on the membership row,
    /// because that is what Finder reads.
    func testTheBadgeItselfRevertsWhenTheConditionClears() throws {
        try seedItem("reverts")
        try store.addPin(
            Pin(fileId: "reverts", domainId: domainId, accountId: "account"),
            members: ["reverts"]
        )
        let source = StoreDecorationSource(store: store)

        XCTAssertEqual(
            DecorationResolver.decorations(
                for: try source.input(domainId: domainId, fileId: "reverts")
            ),
            [ShippedDecorations.keptOffline.identifier]
        )

        _ = try store.recordError(
            domainId: domainId,
            errorClass: .driveQuotaExceeded,
            fileId: "reverts",
            message: "Drive is full"
        )
        XCTAssertEqual(
            DecorationResolver.decorations(
                for: try source.input(domainId: domainId, fileId: "reverts")
            ),
            [ShippedDecorations.needsAttention.identifier],
            "the failure displaces the pin's badge while it lasts"
        )

        try store.clearError(domainId: domainId, errorClass: .driveQuotaExceeded, fileId: "reverts")
        XCTAssertEqual(
            DecorationResolver.decorations(
                for: try source.input(domainId: domainId, fileId: "reverts")
            ),
            [ShippedDecorations.keptOffline.identifier],
            "and the pin's badge comes back on its own (clause 9)"
        )
    }

    // MARK: - The signal

    /// Exactly one signal, always the working set. The **zero per-folder calls** half is not
    /// asserted again here: it is structural, and `DeltaLoopTests`
    /// `testTheSignallingSurfaceCannotExpressAPerFolderSignal` already holds it — `SyncSignalling`
    /// has no member that could carry a container identifier, which is stronger than observing
    /// that one did not happen. Asserting a per-folder call anywhere would be green over nothing:
    /// the system discards those.
    func testOneWorkingSetSignalForTheWholeBatch() async throws {
        try seedItem("a")
        try seedItem("b")
        for fileId in ["a", "b"] {
            _ = try store.recordError(
                domainId: domainId,
                errorClass: .diskFull,
                fileId: fileId,
                message: "no space"
            )
        }

        let signalling = RecordingSignalling()
        let attention = AttentionWorkingSet(
            domainId: domainId,
            store: store,
            signalling: signalling
        )
        let outcome = try await attention.reconcile(fileIds: ["a", "b"])

        XCTAssertEqual(outcome.granted, ["a", "b"])
        XCTAssertEqual(
            signalling.workingSetSignals,
            [domainId],
            "one signal for the batch, not one per item"
        )
    }

    /// A reconciliation that changes nothing signals nothing. Waking the enumerator on every poll
    /// of a healthy domain is the cost this avoids, and it is also the control that proves the
    /// signal above was caused by the change rather than by the call.
    func testAnUnchangedReconciliationDoesNotSignal() async throws {
        try seedItem("quiet")

        let signalling = RecordingSignalling()
        let attention = AttentionWorkingSet(
            domainId: domainId,
            store: store,
            signalling: signalling
        )
        let outcome = try await attention.reconcile(fileIds: ["quiet"])

        XCTAssertFalse(outcome.didChange)
        XCTAssertFalse(outcome.didSignal)
        XCTAssertEqual(signalling.workingSetSignals, [])
    }

    // MARK: - The periodic caller

    /// The half that makes any of this run: something has to reconcile membership, and it cannot
    /// be driven off the change journal. A local `ENOSPC` moves no Drive field, so the tick's
    /// changed-item list never contains the item that just failed — the candidate set has to come
    /// from the error rows and from the `attention` members themselves.
    ///
    /// Without this the resolver would be correct, the plist correct, the item conforming, and no
    /// badge would ever appear on an item that was not already a working-set member for some other
    /// feature's reason.
    func testTheDeltaLoopReconcilesAttentionMembershipAndSignalsOnce() async throws {
        try seedItem("lonely")
        _ = try store.recordError(
            domainId: domainId,
            errorClass: .diskFull,
            fileId: "lonely",
            message: "no space left on device"
        )

        let signalling = RecordingSignalling()
        let loop = DeltaLoop(
            domainId: domainId,
            store: store,
            client: RecordingDriveClient(),
            signalling: signalling
        )
        let outcome = await loop.tick()

        XCTAssertEqual(
            try store.workingSetReasons(domainId: domainId, fileId: "lonely"),
            [.attention],
            "the loop is what grants the reason; nothing else runs on a timer"
        )
        XCTAssertTrue(outcome.didSignalWorkingSet)
        XCTAssertEqual(
            signalling.workingSetSignals,
            [domainId],
            "clause 19 is still one signal per tick — the reconciliation must not send its own"
        )
    }

    /// And a tick with nothing to reconcile stays silent, which is the control for the assertion
    /// above: without it, the signal there could have been the tick's own unconditional call.
    func testATickWithNothingToReconcileStillSignalsNothing() async throws {
        try seedItem("quiet-item")

        let signalling = RecordingSignalling()
        let loop = DeltaLoop(
            domainId: domainId,
            store: store,
            client: RecordingDriveClient(),
            signalling: signalling
        )
        let outcome = await loop.tick()

        XCTAssertFalse(outcome.didSignalWorkingSet)
        XCTAssertEqual(signalling.workingSetSignals, [])
    }

    /// The candidate set has to include items that are *already* badged, or a cleared error would
    /// never remove its row — the badge would be granted once and stay forever.
    func testAClearedErrorIsFoundByTheCandidateSweep() async throws {
        try seedItem("was-failing")
        _ = try store.recordError(
            domainId: domainId,
            errorClass: .driveQuotaExceeded,
            fileId: "was-failing",
            message: "Drive is full"
        )
        let attention = AttentionWorkingSet(
            domainId: domainId,
            store: store,
            signalling: RecordingSignalling()
        )
        _ = try await attention.reconcile()
        XCTAssertEqual(
            try store.workingSetReasons(domainId: domainId, fileId: "was-failing"),
            [.attention]
        )

        // The error row is gone, so the item is no longer in the *first* half of the candidate
        // set. It has to be found by the second.
        try store.clearError(domainId: domainId, errorClass: .driveQuotaExceeded, fileId: "was-failing")
        XCTAssertTrue(try attention.candidates().contains("was-failing"))

        let cleared = try await attention.reconcile()
        XCTAssertEqual(cleared.cleared, ["was-failing"])
        XCTAssertEqual(try store.workingSetReasons(domainId: domainId, fileId: "was-failing"), [])
    }

    // MARK: - No content refetch

    /// The assertion that stops the badge mechanism re-downloading a user's pinned Drive.
    ///
    /// `NSFileProviderItem.h` on `contentVersion`: the system "assumes that the contents have
    /// changed and will trigger a redownload if necessary". A pin and an unpin are local events,
    /// so they must leave both version components byte-identical — the bytes on the row, which is
    /// where the emitted item reads them from.
    func testPinningAndUnpinningLeaveBothVersionComponentsByteIdentical() throws {
        try seedItem("versioned")
        let before = try XCTUnwrap(try store.item(domainId: domainId, fileId: "versioned"))

        try store.addPin(
            Pin(fileId: "versioned", domainId: domainId, accountId: "account"),
            members: ["versioned"]
        )
        let pinned = try XCTUnwrap(try store.item(domainId: domainId, fileId: "versioned"))
        XCTAssertEqual(pinned.contentVersion, before.contentVersion)
        XCTAssertEqual(pinned.metadataVersion, before.metadataVersion)

        // The badge did change, so this is not vacuous.
        let source = StoreDecorationSource(store: store)
        XCTAssertEqual(
            DecorationResolver.decorations(
                for: try source.input(domainId: domainId, fileId: "versioned")
            ),
            [ShippedDecorations.keptOffline.identifier]
        )

        try store.removePin(domainId: domainId, fileId: "versioned")
        let unpinned = try XCTUnwrap(try store.item(domainId: domainId, fileId: "versioned"))
        XCTAssertEqual(
            unpinned.contentVersion,
            before.contentVersion,
            "a badge change that moved contentVersion would refetch every pinned file on unpin"
        )
        XCTAssertEqual(unpinned.metadataVersion, before.metadataVersion)
        XCTAssertEqual(
            DecorationResolver.decorations(
                for: try source.input(domainId: domainId, fileId: "versioned")
            ),
            []
        )
    }

    // MARK: - The source

    /// Clause 10 — membership, inherited or direct, and never materialization.
    func testKeptOfflineFollowsPinMembershipAndNotTheLocalCache() throws {
        try seedItem("root-folder")
        try seedItem("child", isMaterialized: true)
        try seedItem("stranger", isMaterialized: true)
        try store.addPin(
            Pin(fileId: "root-folder", domainId: domainId, accountId: "account"),
            members: ["root-folder", "child"]
        )

        let source = StoreDecorationSource(store: store)
        for fileId in ["root-folder", "child"] {
            XCTAssertTrue(
                try source.input(domainId: domainId, fileId: fileId).isPinned,
                "\(fileId) inherits from the pin root (clause 10)"
            )
        }
        let stranger = try source.input(domainId: domainId, fileId: "stranger")
        XCTAssertFalse(stranger.isPinned, "materialized is a cache, not a promise")
        XCTAssertTrue(stranger.isMaterialized)
        XCTAssertEqual(DecorationResolver.decorations(for: stranger), [])
    }

    /// A3 — shared **by** me. The conjunction is the semantic, and getting it wrong in either
    /// direction is visible here: `shared` alone badges most of a corporate Drive, `ownedByMe`
    /// alone badges every private file the user owns.
    func testSharingNeedsBothDriveFieldsAndBadgesNeitherAlone() throws {
        try seedItem("by-me", isShared: true, isOwnedByMe: true)
        try seedItem("with-me", isShared: true, isOwnedByMe: false)
        try seedItem("mine-alone", isShared: false, isOwnedByMe: true)
        // Google leaves both fields unpopulated for shared-drive items, which arrives here as the
        // defaults — so a shared-drive item does not badge, without a special case for it.
        try seedItem("shared-drive", isShared: false, isOwnedByMe: false)

        let source = StoreDecorationSource(store: store)
        XCTAssertEqual(
            DecorationResolver.decorations(for: try source.input(domainId: domainId, fileId: "by-me")),
            [ShippedDecorations.shared.identifier]
        )
        for fileId in ["with-me", "mine-alone", "shared-drive"] {
            XCTAssertEqual(
                DecorationResolver.decorations(
                    for: try source.input(domainId: domainId, fileId: fileId)
                ),
                [],
                "\(fileId) is not shared *by* this user"
            )
        }
    }

    /// The conflict leg, **filled** by SCR-0017's v5 schema.
    ///
    /// It was a seam for a stated reason: `conflicts` carried `local_file_id` and `remote_file_id`
    /// and nothing that said which side was the original, so answering it would have badged the
    /// conflict copy half the time. The answer is now on the row and it is counter-intuitive enough
    /// to assert both ways: **`remote_file_id` is the original** and `local_file_id` is the copy.
    func testTheConflictSeamFeedsTheResolverWhenItAnswersYes() throws {
        try seedItem("conflicted")
        struct AlwaysConflicted: ConflictAttentionReading {
            func openConflictOriginals(domainId: String, fileIds: [String]) -> Set<String> {
                Set(fileIds)
            }
        }

        let wired = StoreDecorationSource(store: store, conflicts: AlwaysConflicted())
        XCTAssertEqual(
            try wired.attentionCauses(domainId: domainId, fileId: "conflicted"),
            [.openConflictOnOriginal]
        )
        XCTAssertEqual(
            DecorationResolver.decorations(
                for: try wired.input(domainId: domainId, fileId: "conflicted")
            ),
            [ShippedDecorations.needsAttention.identifier]
        )

        // The shipped default now reads the store. With no record, still nothing.
        let shipped = StoreDecorationSource(store: store)
        XCTAssertEqual(
            try shipped.attentionCauses(domainId: domainId, fileId: "conflicted"),
            [],
            "no conflict record, no badge"
        )

        // With one, the **original** badges and the conflict copy does not.
        try seedItem("the-copy")
        _ = try store.recordConflict(
            Conflict(
                domainId: domainId,
                localFileId: "the-copy",
                localDisplayName: "conflicted (conflicted copy — MacBook — 14 Aug).bin",
                remoteFileId: "conflicted",
                remoteDisplayName: "conflicted.bin",
                resolution: .bothPresented
            )
        )
        XCTAssertEqual(
            try shipped.attentionCauses(domainId: domainId, fileId: "conflicted"),
            [.openConflictOnOriginal],
            "the original is the file the user was already working with"
        )
        XCTAssertEqual(
            try shipped.attentionCauses(domainId: domainId, fileId: "the-copy"),
            [],
            "badging the copy would send the user to the file they did not create"
        )
    }

    /// The batch reads chunk their `IN (…)` list below SQLite's bound-variable ceiling, and a
    /// wrong boundary loses rows silently — the items past it would resolve to no decoration,
    /// which is indistinguishable from having nothing to show. A page larger than one chunk is
    /// realistic: `StoreTuning.defaultPageSize` is 1,000 and the chunk is 900.
    func testDecorationsResolveAcrossAChunkBoundary() throws {
        let fileIds = (0..<1_100).map { "f-\(String(format: "%04d", $0))" }
        try store.upsertItems(
            fileIds.map {
                Item(
                    fileId: $0,
                    domainId: domainId,
                    parentId: "root",
                    name: "\($0).bin",
                    mimeType: DriveMimeType.binary,
                    contentVersion: "aa",
                    metadataVersion: "bb"
                )
            }
        )
        try store.addPin(
            Pin(fileId: "root-pin", domainId: domainId, accountId: "account"),
            members: fileIds
        )
        // The last item is well past the first chunk, which is where a boundary bug hides.
        _ = try store.recordError(
            domainId: domainId,
            errorClass: .diskFull,
            fileId: try XCTUnwrap(fileIds.last),
            message: "no space"
        )

        let rows = try store.itemPage(domainId: domainId, parentId: "root", after: nil, limit: 1_000)
        let inputs = try StoreDecorationSource(store: store)
            .inputs(domainId: domainId, rows: rows + [XCTUnwrap(try store.item(
                domainId: domainId,
                fileId: try XCTUnwrap(fileIds.last)
            ))])

        XCTAssertGreaterThan(inputs.count, StoreTuning.maximumBoundIdentifiers)
        XCTAssertTrue(
            inputs.values.allSatisfy(\.isPinned),
            "every item is a pin member; one chunk's worth resolving as unpinned is the bug"
        )
        XCTAssertEqual(inputs[try XCTUnwrap(fileIds.last)]?.attention, .diskExhausted)
    }

    /// Domain scoping. Drive's fileId is unique per resource, not per account, so two signed-in
    /// accounts in one shared drive see the same one — a decoration read that ignored the domain
    /// would badge the other account's item.
    func testDecorationStateIsScopedToItsDomain() throws {
        let other = "domain-other"
        try seedItem("same-file-id")
        try store.upsertItems([
            Item(
                fileId: "same-file-id",
                domainId: other,
                name: "same-file-id.bin",
                mimeType: DriveMimeType.binary,
                contentVersion: "aa",
                metadataVersion: "bb"
            )
        ])
        try store.addPin(
            Pin(fileId: "same-file-id", domainId: domainId, accountId: "account"),
            members: ["same-file-id"]
        )
        _ = try store.recordError(
            domainId: domainId,
            errorClass: .diskFull,
            fileId: "same-file-id",
            message: "no space"
        )

        let source = StoreDecorationSource(store: store)
        XCTAssertEqual(
            DecorationResolver.decorations(
                for: try source.input(domainId: other, fileId: "same-file-id")
            ),
            [],
            "the other account's item carries neither the pin nor the error"
        )
        XCTAssertEqual(
            DecorationResolver.decorations(
                for: try source.input(domainId: domainId, fileId: "same-file-id")
            ),
            [ShippedDecorations.needsAttention.identifier]
        )
    }
}
