import AppCore
import SyncStore
import XCTest

/// Clauses 1, 2, 3 and 13 as a table (AC2 layer (a), and the `beforeFirstSyncComponent` row).
final class ConflictDecisionTests: XCTestCase {
    private func inputs(
        base: String? = "aa",
        remote: String = "bb",
        local: String? = nil,
        remoteChecksum: String? = nil,
        mimeType: String = DriveMimeType.binary,
        inFlight: Bool = false
    ) -> ConflictDecision.Inputs {
        ConflictDecision.Inputs(
            baseContentComponentHex: base,
            remoteContentVersionHex: remote,
            localChecksum: local,
            remoteChecksum: remoteChecksum,
            mimeType: mimeType,
            hasUploadInFlight: inFlight
        )
    }

    // MARK: - Clause 1

    func testAMatchingContentVersionIsNotAConflict() {
        XCTAssertEqual(
            ConflictDecision.decide(inputs(base: "same", remote: "same")),
            .proceedNormally
        )
        XCTAssertFalse(
            ConflictDecision.needsChecksumComparison(inputs(base: "same", remote: "same")),
            "clause 2a — a clean match must not cost a full read of the clone"
        )
    }

    // MARK: - AC2(a) — clause 2's suppression

    /// The two rows AC2 names. Both are "same bytes, something else moved".
    func testByteIdenticalContentSuppressesTheConflictWhateverMovedTheIdentity() {
        // (same bytes, later mtime) and (same bytes, remote `version` advanced by a metadata-only
        // change) both reach here as "the remote content identity moved"; the checksums decide.
        for label in ["later mtime", "metadata-only version bump"] {
            XCTAssertEqual(
                ConflictDecision.decide(
                    inputs(local: "d41d8cd9", remoteChecksum: "d41d8cd9")
                ),
                .metadataOnlyReconciliation,
                label
            )
        }
    }

    /// **The positive control AC2's own note demands.** A differing checksum *must* produce a
    /// conflict, or the suppression row above is passing because nothing is being decided.
    func testADifferingChecksumMustProduceAConflict() {
        XCTAssertEqual(
            ConflictDecision.decide(inputs(local: "aaaa", remoteChecksum: "bbbb")),
            .conflict(.contentDivergence)
        )
    }

    /// *Passes while broken:* a fixture supplying no `md5Checksum` on either side. Optional
    /// equality makes `nil == nil` true, every row goes green, and clause 2 suppresses every
    /// conflict it exists to detect — silently, and only for the class of files Drive omits a
    /// checksum for (R3).
    func testTwoAbsentChecksumsDoNotCountAsAgreement() {
        XCTAssertEqual(
            ConflictDecision.decide(inputs(local: nil, remoteChecksum: nil)),
            .conflict(.contentDivergence),
            "absence is cannot-decide, and cannot-decide takes the conservative arm"
        )
        XCTAssertEqual(
            ConflictDecision.decide(inputs(local: "aaaa", remoteChecksum: nil)),
            .conflict(.contentDivergence)
        )
        XCTAssertEqual(
            ConflictDecision.decide(inputs(local: nil, remoteChecksum: "aaaa")),
            .conflict(.contentDivergence)
        )
        XCTAssertEqual(
            ConflictDecision.decide(inputs(local: "", remoteChecksum: "")),
            .conflict(.contentDivergence),
            "and an empty string is absence too, not a checksum that happens to be blank"
        )
    }

    /// Drive returns lowercase hex and so does `LocalChecksum`, but a case difference must not read
    /// as divergence — the cost of that mistake is a duplicate of every file the user saves.
    func testChecksumComparisonIsCaseInsensitive() {
        XCTAssertEqual(
            ConflictDecision.decide(inputs(local: "ABCDEF", remoteChecksum: "abcdef")),
            .metadataOnlyReconciliation
        )
    }

    // MARK: - The `beforeFirstSyncComponent` row

    /// The system's marker for "no version the extension ever assigned". Byte-compared it always
    /// mismatches, so without a row for it clause 1 opens a conflict on a file that never diverged.
    func testABaseCarryingTheBeforeFirstSyncMarkerFallsToTheChecksumTest() {
        let marker = ConflictDecision.beforeFirstSyncHex
        XCTAssertFalse(marker.isEmpty, "the marker must have been read, or this row proves nothing")

        // Same bytes → no conflict, even though the version comparison could never have matched.
        XCTAssertEqual(
            ConflictDecision.decide(
                inputs(base: marker, local: "abcdef", remoteChecksum: "abcdef")
            ),
            .metadataOnlyReconciliation
        )
        // Different bytes, or no checksum to decide with → the conservative arm. Its cost is one
        // extra file; the other arm's cost is an overwrite.
        XCTAssertEqual(
            ConflictDecision.decide(inputs(base: marker, local: "abcdef", remoteChecksum: "ffffff")),
            .conflict(.contentDivergence)
        )
        XCTAssertEqual(
            ConflictDecision.decide(inputs(base: marker)),
            .conflict(.contentDivergence)
        )
        // And it never reads as a match, however the remote version happens to be spelled.
        XCTAssertEqual(
            ConflictDecision.decide(inputs(base: marker, remote: marker)),
            .conflict(.contentDivergence),
            "a marker on both sides is still two unknowns, not an agreement"
        )
    }

    func testAnAbsentBaseVersionIsTreatedLikeTheMarker() {
        XCTAssertEqual(ConflictDecision.decide(inputs(base: nil)), .conflict(.contentDivergence))
        XCTAssertEqual(ConflictDecision.decide(inputs(base: "")), .conflict(.contentDivergence))
    }

    // MARK: - Clause 4's cause

    func testAnInFlightUploadOnlyChangesTheCauseAndNeverTheVerdict() {
        XCTAssertEqual(
            ConflictDecision.decide(inputs(local: "aaaa", remoteChecksum: "bbbb", inFlight: true)),
            .conflict(.uploadRace)
        )
        // It cannot manufacture a conflict out of a clean match.
        XCTAssertEqual(
            ConflictDecision.decide(inputs(base: "same", remote: "same", inFlight: true)),
            .proceedNormally
        )
        // Nor out of byte-identical content.
        XCTAssertEqual(
            ConflictDecision.decide(
                inputs(local: "aaaa", remoteChecksum: "aaaa", inFlight: true)
            ),
            .metadataOnlyReconciliation
        )
    }

    // MARK: - Clause 13

    func testWorkspaceNativeIsExcludedBeforeAnythingElseIsConsidered() {
        for mimeType in [
            "application/vnd.google-apps.document",
            "application/vnd.google-apps.spreadsheet",
            "application/vnd.google-apps.presentation",
        ] {
            XCTAssertEqual(
                ConflictDecision.decide(
                    inputs(local: "aaaa", remoteChecksum: "bbbb", mimeType: mimeType)
                ),
                .workspaceNativeExcluded,
                mimeType
            )
            XCTAssertFalse(
                ConflictDecision.needsChecksumComparison(inputs(mimeType: mimeType)),
                "no checksum is read for a Workspace-native item"
            )
        }
    }

    /// A folder and a shortcut carry the same MIME prefix and are **not** Workspace-native
    /// documents. Excluding them here would silently exclude every folder from the feature.
    func testFoldersAndShortcutsAreNotWorkspaceNative() {
        XCTAssertFalse(ConflictDecision.isWorkspaceNative(DriveMimeType.folder))
        XCTAssertFalse(ConflictDecision.isWorkspaceNative(DriveMimeType.shortcut))
        XCTAssertTrue(ConflictDecision.isWorkspaceNative("application/vnd.google-apps.document"))
        XCTAssertFalse(ConflictDecision.isWorkspaceNative(DriveMimeType.binary))
    }
}
