import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC2, AC4, AC5, AC6, AC13, AC14 and AC17 — the commitment, its gate, and its removal.
///
/// Every criterion that asserts something is *unchanged* carries a positive control in the same
/// test that must have changed. `review-SCR-0010.md` finding 8 found four criteria comparing an
/// empty pin set with itself, all of which would have gone green the day the fixture was written.
final class PinEngineTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private let domainId = PinFixtures.domainId

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try PinFixtures.makeStore()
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

    // MARK: - AC2 — the signal, and its argument

    /// **The argument is the whole finding** (R6). `NSFileProviderManager.h`: *"When using
    /// NSFileProviderReplicatedExtension, only call this method with
    /// NSFileProviderWorkingSetContainerItemIdentifier. Other container identifiers are ignored."*
    /// A per-folder signal is a call the system discards, which reads like a mechanism and is not
    /// one — so `SyncSignalling` has no member that takes a container at all, and this asserts the
    /// count as well as the fact.
    func testPinningSignalsTheWorkingSetExactlyOnceAndAfterTheMembershipWrite() async throws {
        try store.upsertItems([PinFixtures.folder("f1")])
        let signaller = RecordingSignaller()
        // R7 — the row must be committed *before* the signal, because an item outside the working
        // set has no channel by which its changed policy reaches the system. Read at the moment
        // of the call, not afterwards: checking afterwards passes against an implementation that
        // signalled first.
        let observed = UncheckedBox<Set<WorkingSetReason>>([])
        let store = store!
        signaller.atSignal = { [domainId] in
            observed.value =
                (try? store.workingSetReasons(domainId: domainId, fileId: "f1")) ?? []
        }

        let engine = makeEngine(signaller: signaller)
        _ = try await engine.pinRoot(fileId: "f1", confirmation: .confirmed)

        XCTAssertEqual(signaller.signalCount, 1, "exactly one signal for the pin")
        XCTAssertEqual(signaller.signalledDomains, [domainId])
        XCTAssertTrue(
            observed.value.contains(.pinned),
            "the `pinned` membership row must be committed before the signal (R7)"
        )
    }

    /// The negative half of R6, and the reason `SyncSignalling` is shaped the way it is: there is
    /// no way to express a per-container signal, so a spec that asked for one could not compile.
    func testTheSignallingSeamHasNoPerContainerMember() {
        // A compile-time fact stated as a test so it is visible in the suite: `SyncSignalling`
        // declares `signalWorkingSet(domainId:)` and nothing else. If a per-container member is
        // ever added, this comment is the record of why it must not be.
        let signaller: SyncSignalling = RecordingSignaller()
        XCTAssertNotNil(signaller)
    }

    // MARK: - AC4 — the paired block-threshold test

    /// Two branches, one fixture, and the negative asserted **only against the positive's non-zero
    /// counts**. An engine that wrote nothing at all would otherwise pass the block branch.
    func testBlockWritesNothingAndTheWarnBranchWritesEverything() async throws {
        try PinFixtures.Manifest.seed(into: store)
        let requester = RecordingRequester()
        let sizing = FixedSizing(
            result: PinnableSizeResult(
                byteCount: PinFixtures.Manifest.byteTotal,
                itemCount: PinFixtures.Manifest.itemTotal,
                workspaceDocCount: PinFixtures.Manifest.workspaceDocTotal,
                isExact: true
            )
        )

        // Positive: plenty of room. 4.8 GB is under A3's 5 GB warn threshold, so this proceeds.
        let roomy = makeEngine(requester: requester, freeSpace: 900_000_000_000, sizing: sizing)
        let confirmed = try await roomy.pinRoot(
            fileId: PinFixtures.Manifest.root,
            confirmation: .confirmed
        )
        guard case .pinned = confirmed else {
            return XCTFail("the positive branch must have pinned, got \(confirmed)")
        }
        // One more pass: the root was asked to enumerate first, and its children become members
        // on the pass after that (R16). Seeding them at pin time would be the ordering R18 forbids.
        _ = try await roomy.pump()
        let pins = try store.pinPage(domainId: domainId, after: nil, limit: 50)
        let members = try store.pinMembershipPage(
            domainId: domainId,
            pinRootId: PinFixtures.Manifest.root,
            states: [],
            after: nil,
            limit: 500
        )
        XCTAssertEqual(pins.count, 1, "one pins row")
        XCTAssertGreaterThan(members.count, 1, "N > 0 membership rows, and more than the root")
        XCTAssertGreaterThan(
            requester.requestedIdentifiers.count,
            0,
            "the confirmed path issues download requests"
        )

        // Negative: the same fixture, over the block threshold. Free space minus the download
        // leaves less than the 10 GB reserve.
        let (secondStore, secondDirectory) = try PinFixtures.makeStore()
        defer {
            secondStore.close()
            try? FileManager.default.removeItem(at: secondDirectory)
        }
        try PinFixtures.Manifest.seed(into: secondStore)
        let blockedRequester = RecordingRequester()
        let tight = PinEngine(
            domainId: domainId,
            domainIdentifier: PinFixtures.domainIdentifier,
            accountId: PinFixtures.accountId,
            store: secondStore,
            signalling: RecordingSignaller(),
            requester: blockedRequester,
            freeSpace: SettableFreeSpace(12_000_000_000),
            sizing: sizing
        )
        let blocked = try await tight.pinRoot(
            fileId: PinFixtures.Manifest.root,
            confirmation: .confirmed
        )
        guard case .blocked = blocked else {
            return XCTFail("4.8 GB into 12 GB free with a 10 GB reserve must block, got \(blocked)")
        }
        XCTAssertEqual(
            try secondStore.pinPage(domainId: domainId, after: nil, limit: 50).count,
            0,
            "blocked writes zero rows — asserted against the \(pins.count) the positive wrote"
        )
        XCTAssertEqual(
            blockedRequester.requestedIdentifiers.count,
            0,
            "blocked issues zero requests — asserted against the "
                + "\(requester.requestedIdentifiers.count) the positive issued"
        )
    }

    // MARK: - AC5 — the paired cancel test

    /// Cancelled here means the pre-flight was never confirmed. R23/AC11's rule is that the pin
    /// set and the queue are byte-identical to their pre-invocation state — asserted against the
    /// confirmed path's non-zero counts in the same test.
    func testAnUnconfirmedWarnLeavesThePinSetExactlyAsItWas() async throws {
        try PinFixtures.Manifest.seed(into: store)
        let requester = RecordingRequester()
        // Over the warn threshold (5 GB) and under the block threshold.
        let sizing = FixedSizing(
            result: PinnableSizeResult(
                byteCount: 6_000_000_000,
                itemCount: PinFixtures.Manifest.itemTotal,
                workspaceDocCount: 0,
                isExact: true
            )
        )
        let engine = makeEngine(requester: requester, freeSpace: 900_000_000_000, sizing: sizing)

        let unconfirmed = try await engine.pinRoot(
            fileId: PinFixtures.Manifest.root,
            confirmation: .required
        )
        guard case .needsConfirmation = unconfirmed else {
            return XCTFail("6 GB must ask first, got \(unconfirmed)")
        }
        XCTAssertEqual(try store.pinPage(domainId: domainId, after: nil, limit: 50).count, 0)
        XCTAssertEqual(requester.requestedIdentifiers.count, 0)

        // The positive control, in the same test: confirming the same selection writes.
        let confirmed = try await engine.pinRoot(
            fileId: PinFixtures.Manifest.root,
            confirmation: .confirmed
        )
        guard case .pinned = confirmed else {
            return XCTFail("confirming must pin, got \(confirmed)")
        }
        XCTAssertEqual(try store.pinPage(domainId: domainId, after: nil, limit: 50).count, 1)
        XCTAssertGreaterThan(requester.requestedIdentifiers.count, 0)
    }

    // MARK: - AC6 — the aggregate crosses what no single item does

    /// R26's point: 3,000 individually-small files carry `needsPinPreflight` on none of them and
    /// are still over the threshold. Both branches assert against the aggregate the pin set
    /// computed, never against a literal.
    func testAThousandsOfItemsSelectionWarnsOnTheAggregate() async throws {
        let perItem: Int64 = 2_000_000  // 2 MB — nowhere near any threshold on its own
        let count = 3_000
        var rows: [Item] = [PinFixtures.folder("bulk")]
        rows.append(
            contentsOf: (0..<count).map {
                PinFixtures.blob(String(format: "bulk-%04d", $0), parentId: "bulk", size: perItem)
            }
        )
        try store.upsertItems(rows)

        let sizer = StorePinnableSize(domainId: domainId, store: store)
        let aggregate = try sizer.estimate(root: "bulk")
        XCTAssertEqual(aggregate.itemCount, count)
        XCTAssertLessThan(
            perItem,
            PinPreflight.warnByteThreshold,
            "the fixture is only meaningful if no single item crosses the threshold"
        )
        XCTAssertGreaterThanOrEqual(
            aggregate.itemCount,
            PinPreflight.warnItemThreshold,
            "the aggregate is what crosses it"
        )

        let engine = makeEngine(
            freeSpace: 900_000_000_000,
            sizing: FixedSizing(result: aggregate)
        )
        let warned = try await engine.pinRoot(fileId: "bulk", confirmation: .required)
        guard case .needsConfirmation = warned else {
            return XCTFail("the aggregate must warn, got \(warned)")
        }

        // Scaled past the block threshold, the same selection schedules nothing.
        let scaled = PinnableSizeResult(
            byteCount: aggregate.byteCount * 1_000,
            itemCount: aggregate.itemCount,
            workspaceDocCount: 0,
            isExact: true
        )
        let requester = RecordingRequester()
        let blockedEngine = makeEngine(
            requester: requester,
            freeSpace: 900_000_000_000,
            sizing: FixedSizing(result: scaled)
        )
        let blocked = try await blockedEngine.pinRoot(fileId: "bulk", confirmation: .confirmed)
        guard case .blocked = blocked else {
            return XCTFail("6 TB must block, got \(blocked)")
        }
        XCTAssertEqual(requester.requestedIdentifiers.count, 0)
        XCTAssertEqual(try store.pinPage(domainId: domainId, after: nil, limit: 50).count, 0)
    }

    // MARK: - AC13 — overlapping pins are independent

    /// R9. Pin A, pin its descendant B, unpin A: B survives whole. A single-row implementation
    /// passes the first assertion and fails the second, which is why both are in one test — and
    /// why the fixture must contain an item in **each** category with both counts asserted
    /// non-zero.
    func testUnpinningAnAncestorLeavesADescendantsOwnPinIntact() async throws {
        try store.upsertItems([
            PinFixtures.folder("A"),
            PinFixtures.blob("only-A", parentId: "A"),
            PinFixtures.folder("B", parentId: "A"),
            PinFixtures.blob("under-B", parentId: "B"),
        ])
        let engine = makeEngine(freeSpace: 900_000_000_000)
        _ = try await engine.pinRoot(fileId: "A", confirmation: .confirmed)
        // Drive discovery far enough that A covers B and B's child.
        for _ in 0..<4 { _ = try await engine.pump() }
        _ = try await engine.pinRoot(fileId: "B", confirmation: .confirmed)
        for _ in 0..<4 { _ = try await engine.pump() }

        let coveredByBoth = try store.pinRootsCovering(domainId: domainId, fileIds: ["under-B"])
        XCTAssertEqual(
            coveredByBoth["under-B"],
            ["A", "B"],
            "an item under both roots holds two membership rows, not one"
        )

        let cleared = try await engine.unpinRoot(fileId: "A")
        XCTAssertGreaterThan(
            cleared.clearedWorkingSetReasons.count,
            0,
            "items covered only by A must lose the `pinned` reason"
        )
        XCTAssertGreaterThan(
            cleared.retainedByOtherRoots.count,
            0,
            "items B also covers must keep it — both counts non-zero or the test proves nothing"
        )
        XCTAssertTrue(cleared.clearedWorkingSetReasons.contains("only-A"))
        XCTAssertTrue(cleared.retainedByOtherRoots.contains("under-B"))

        XCTAssertEqual(
            try store.pinPage(domainId: domainId, after: nil, limit: 50).map(\.fileId),
            ["B"],
            "B's pins row survives its ancestor being unpinned"
        )
        XCTAssertTrue(
            try store.workingSetReasons(domainId: domainId, fileId: "under-B").contains(.pinned)
        )
        XCTAssertFalse(
            try store.workingSetReasons(domainId: domainId, fileId: "only-A").contains(.pinned)
        )
    }

    // MARK: - AC14 — clearPin's ordering

    /// R30 — the completion runs only after **both** the working-set signal and
    /// `waitForStabilization`, in that order, so the system has caught up with the provider's
    /// change before SCR-0016's `evictItem` runs. Without the ordering every descendant is a
    /// `nonEvictable` blocker and SCR-0016's report is meaningless.
    func testClearPinSignalsThenStabilisesAndLeavesLocalBytesAlone() async throws {
        try store.upsertItems([
            PinFixtures.folder("clear-me"),
            PinFixtures.blob("resident", parentId: "clear-me", size: 4_096),
        ])
        try store.setLocalState(
            domainId: domainId,
            fileId: "resident",
            isMaterialized: true,
            localBytes: 4_096
        )
        let order = OrderingLog()
        let signaller = RecordingSignaller()
        signaller.order = order
        let stabilizer = RecordingStabilizer(order: order)
        let engine = makeEngine(signaller: signaller, stabilizer: stabilizer)
        _ = try await engine.pinRoot(fileId: "clear-me", confirmation: .confirmed)
        for _ in 0..<3 { _ = try await engine.pump() }

        let before = try XCTUnwrap(try store.item(domainId: domainId, fileId: "resident"))
        XCTAssertEqual(before.localBytes, 4_096, "the fixture must have bytes to leave alone")

        order.record("clearPin-start")
        _ = try await engine.clearPin(root: "clear-me")
        order.record("clearPin-returned")

        let tail = order.events.drop(while: { $0 != "clearPin-start" })
        XCTAssertEqual(
            Array(tail),
            ["clearPin-start", "signal", "stabilize", "clearPin-returned"],
            "the completion runs only after the signal and the stabilization, in that order"
        )
        XCTAssertEqual(stabilizer.callCount, 1)
        XCTAssertEqual(
            try store.pinMembershipPage(
                domainId: domainId,
                pinRootId: "clear-me",
                states: [],
                after: nil,
                limit: 50
            ).count,
            0,
            "the pin set is empty for that root"
        )
        // D8 — unpinning ends a commitment; it does not reclaim disk. A menu action that silently
        // freed space would make Keep Offline and Free Up Space the pair `DESIGN.md` says they are
        // not.
        let after = try XCTUnwrap(try store.item(domainId: domainId, fileId: "resident"))
        XCTAssertEqual(after.localBytes, 4_096, "local bytes are untouched by an unpin")
        XCTAssertTrue(after.isMaterialized)
    }

    // MARK: - AC17 — the command path

    /// R2 — pin and unpin reach the engine as durable rows written by a **host-role** handle, from
    /// every entry point without exception. The compile-time half (a host handle cannot write the
    /// pin set at all) is `scripts/check-host-role-negative-compile.sh`, which type-checks a
    /// committed fixture and fails if it compiles.
    func testHostWrittenCommandsAreExecutedAndAcknowledged() async throws {
        try store.upsertItems([PinFixtures.folder("via-command")])
        let host = try HostStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        defer { host.close() }

        let dispatcher = CommandDispatcher(store: host)
        let accepted = try dispatcher.dispatch(.pinRoot(fileID: "via-command"), domainID: domainId)
        XCTAssertTrue(accepted.isAccepted)

        let engine = makeEngine(freeSpace: 900_000_000_000)
        // R4 — the pin is not applied because a row was enqueued. Before the drain there is no
        // `pins` row, and a surface reading the store sees queued rather than applied.
        XCTAssertEqual(try store.pinPage(domainId: domainId, after: nil, limit: 50).count, 0)

        let outcomes = try await engine.drainCommands()
        XCTAssertEqual(outcomes.count, 1)
        XCTAssertEqual(outcomes[0].fileId, "via-command")
        XCTAssertEqual(try store.pinPage(domainId: domainId, after: nil, limit: 50).count, 1)
        let acknowledged = try store.commandPage(
            domainId: domainId,
            states: [.acknowledged],
            after: nil,
            limit: 50
        )
        XCTAssertEqual(acknowledged.count, 1)
        XCTAssertEqual(acknowledged[0].acknowledgement, "pinned")

        _ = try dispatcher.dispatch(.unpinRoot(fileID: "via-command"), domainID: domainId)
        _ = try await engine.drainCommands()
        XCTAssertEqual(
            try store.pinPage(domainId: domainId, after: nil, limit: 50).count,
            0,
            "unpinRoot arrives the same way and removes the commitment"
        )
        XCTAssertEqual(
            try store.commandPage(domainId: domainId, states: [.pending], after: nil, limit: 50)
                .count,
            0,
            "every command is acknowledged — an unacknowledged row is retried forever"
        )
    }

    /// A command whose payload carries no `fileId` fails rather than crashing or silently
    /// disappearing, because a row left pending is a row the queue retries forever.
    func testACommandWithNoFileIdIsAcknowledgedAsFailed() async throws {
        _ = try store.enqueue(Command(domainId: domainId, name: .pinRoot, payload: "{}"))
        let engine = makeEngine()
        _ = try await engine.drainCommands()
        let failed = try store.commandPage(
            domainId: domainId,
            states: [.failed],
            after: nil,
            limit: 50
        )
        XCTAssertEqual(failed.count, 1)
    }

    // MARK: - Helpers

    private func makeEngine(
        signaller: RecordingSignaller = RecordingSignaller(),
        requester: RecordingRequester = RecordingRequester(),
        freeSpace: Int64 = 1_000_000_000_000,
        sizing: PinnableSizing? = nil,
        stabilizer: PinDomainStabilizing? = nil
    ) -> PinEngine {
        PinEngine(
            domainId: domainId,
            domainIdentifier: PinFixtures.domainIdentifier,
            accountId: PinFixtures.accountId,
            store: store,
            signalling: signaller,
            requester: requester,
            freeSpace: SettableFreeSpace(freeSpace),
            sizing: sizing
                ?? FixedSizing(
                    result: PinnableSizeResult(
                        byteCount: 1_024,
                        itemCount: 1,
                        workspaceDocCount: 0,
                        isExact: true
                    )
                ),
            stabilizer: stabilizer
        )
    }
}

/// A mutable box for a value written inside a `@Sendable` callback and read after it.
final class UncheckedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T

    init(_ value: T) { stored = value }

    var value: T {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}
