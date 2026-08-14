import AppCore
import SyncStore
import XCTest

/// AC10 — deletion semantics, driven through the delta the change loop actually applies.
///
/// The whole test rests on SCR-0005 clause 16 as **written**: "Permanent removals report through
/// `didDeleteItems(withIdentifiers:)`. A **trash** is not a delete: the SDK defines it as the item's
/// `parentItemIdentifier` becoming `.trashContainer`, so it reports through `didUpdate(_:)` with the
/// new parent, and untrash likewise." An out-of-family review summarised this the other way round;
/// building to that summary would auto-close records on trash, which clause 20 forbids.
final class ConflictDeltaEffectsTests: XCTestCase {
    private var record: Conflict {
        var conflict = Conflict(
            domainId: "d",
            localFileId: "copy",
            localDisplayName: "copy.pdf",
            remoteFileId: "original",
            remoteDisplayName: "plan.pdf"
        )
        conflict.id = 7
        return conflict
    }

    private func item(fileId: String, parentId: String, trashed: Bool) -> Item {
        Item(
            fileId: fileId,
            domainId: "d",
            parentId: parentId,
            name: "\(fileId).pdf",
            mimeType: DriveMimeType.binary,
            contentVersion: "aa",
            metadataVersion: "bb",
            isTrashed: trashed
        )
    }

    // MARK: - Permanent deletion closes

    func testAPermanentDeletionOfEitherSideClosesTheRecord() {
        for deleted in ["copy", "original"] {
            let effects = ConflictDeltaEffects.effects(
                delta: EnumerationDelta(domainId: "d", deletions: [deleted]),
                openRecords: [record]
            )
            XCTAssertEqual(effects.closures, [7], deleted)
            XCTAssertEqual(effects.trashMarks, [], deleted)
        }
    }

    func testADeletionOfAnUnrelatedFileTouchesNothing() {
        let effects = ConflictDeltaEffects.effects(
            delta: EnumerationDelta(domainId: "d", deletions: ["someone-else"]),
            openRecords: [record]
        )
        XCTAssertTrue(effects.isEmpty)
    }

    // MARK: - Trash marks, and does not close

    /// *Passes while broken:* closing on "the fileId no longer appears in this parent's page" — a
    /// trashed file still leaves its former parent's enumeration (SCR-0005 AC12), so that
    /// implementation passes the delete half and then silently clears the needs-attention state on
    /// a file the user can still restore.
    func testATrashLeavesTheRecordOpenAndMarksIt() {
        let effects = ConflictDeltaEffects.effects(
            delta: EnumerationDelta(
                domainId: "d",
                upserts: [
                    item(
                        fileId: "original",
                        parentId: EnumerationContainer.trashSentinel,
                        trashed: true
                    )
                ]
            ),
            openRecords: [record]
        )
        XCTAssertEqual(effects.closures, [], "a trash is not a delete")
        XCTAssertEqual(
            effects.trashMarks,
            [ConflictDeltaEffects.TrashMark(recordId: 7, side: .original, isTrashed: true)]
        )
    }

    func testAnUntrashClearsTheMark() {
        var trashed = record
        trashed.isRemoteTrashed = true
        let effects = ConflictDeltaEffects.effects(
            delta: EnumerationDelta(
                domainId: "d",
                upserts: [item(fileId: "original", parentId: "parent", trashed: false)]
            ),
            openRecords: [trashed]
        )
        XCTAssertEqual(effects.closures, [])
        XCTAssertEqual(
            effects.trashMarks,
            [ConflictDeltaEffects.TrashMark(recordId: 7, side: .original, isTrashed: false)]
        )
    }

    /// An ordinary update to a file already in the state the record holds writes nothing. Without
    /// this, every enumeration tick would rewrite every conflict row.
    func testAnUnchangedTrashStateProducesNoWrite() {
        let effects = ConflictDeltaEffects.effects(
            delta: EnumerationDelta(
                domainId: "d",
                upserts: [item(fileId: "original", parentId: "parent", trashed: false)]
            ),
            openRecords: [record]
        )
        XCTAssertTrue(effects.isEmpty)
    }

    func testBothSidesTrashedAreMarkedIndependently() {
        let effects = ConflictDeltaEffects.effects(
            delta: EnumerationDelta(
                domainId: "d",
                upserts: [
                    item(
                        fileId: "copy",
                        parentId: EnumerationContainer.trashSentinel,
                        trashed: true
                    ),
                    item(
                        fileId: "original",
                        parentId: EnumerationContainer.trashSentinel,
                        trashed: true
                    ),
                ]
            ),
            openRecords: [record]
        )
        XCTAssertEqual(
            Set(effects.trashMarks.map(\.side)),
            [.conflictCopy, .original]
        )
    }

    // MARK: - Applying

    func testApplyingClosesWithClosedByDeletionAndMarksTrashSides() throws {
        let records = FakeConflictRecords()
        let stored = try records.open(record)
        let closure = ConflictDeltaEffects.Effects(
            closures: [stored.id!],
            trashMarks: [
                ConflictDeltaEffects.TrashMark(
                    recordId: stored.id!,
                    side: .conflictCopy,
                    isTrashed: true
                )
            ]
        )
        try ConflictDeltaEffects.apply(closure, to: records, at: Date(timeIntervalSince1970: 42))

        let after = records.records[stored.id!]
        XCTAssertEqual(after?.resolution, .closedByDeletion)
        XCTAssertEqual(after?.closedAt, Date(timeIntervalSince1970: 42))
        XCTAssertTrue(after?.isLocalTrashed ?? false)
        XCTAssertNil(
            after?.closureAcknowledgedAt,
            "clause 20a — the closure is not acknowledged until the host has actually shown it"
        )
    }

    func testTouchedFileIdsCoversBothDeletionsAndUpserts() {
        let ids = ConflictDeltaEffects.touchedFileIds(
            EnumerationDelta(
                domainId: "d",
                upserts: [item(fileId: "a", parentId: "p", trashed: false)],
                deletions: ["b"]
            )
        )
        XCTAssertEqual(Set(ids), ["a", "b"])
    }
}
