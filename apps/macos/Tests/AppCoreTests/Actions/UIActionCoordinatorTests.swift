#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import XCTest

    @testable import AppCore

    /// AC6, AC9, AC11, AC14 and AC15 — what the FileProviderUI controller decides, and how each
    /// request ends.
    ///
    /// The controller itself is a shell: the system instantiating an
    /// `FPUIActionExtensionViewController` needs a registered domain and a signed build, so what
    /// runs here is every decision it makes, driven through the coordinator it delegates to.
    final class UIActionCoordinatorTests: XCTestCase {
        /// Records what a confirmation would schedule. AC11/AC14 are about a count of zero, and a
        /// count of zero only means something if the same recorder can reach a non-zero one.
        private final class ScheduleRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var scheduled: [[String]] = []

            var handlers: UIActionHandlers {
                UIActionHandlers(
                    schedulePin: { [self] entries in
                        lock.lock()
                        scheduled.append(entries.map(\.filename))
                        lock.unlock()
                    },
                    presentExport: { _ in },
                    presentConflict: { _ in }
                )
            }

            var scheduledCount: Int {
                lock.lock()
                defer { lock.unlock() }
                return scheduled.reduce(0) { $0 + $1.count }
            }
        }

        private let roomyDisk = DiskCapacity(
            freeBytes: 500_000_000_000,
            totalBytes: 512_000_000_000
        )

        private func entry(
            _ name: String,
            isWorkspaceDoc: Bool = false,
            isPinned: Bool = false,
            bytes: Int64? = 1_000
        ) -> SelectionEntry {
            SelectionEntry(
                identifier: NSFileProviderItemIdentifier("gdrive:d:myDrive:\(name)"),
                filename: name,
                isWorkspaceDoc: isWorkspaceDoc,
                isPinned: isPinned,
                byteCount: bytes
            )
        }

        private func make() -> (UIActionCoordinator, ScheduleRecorder, RecordingRequestTerminator) {
            let recorder = ScheduleRecorder()
            let terminator = RecordingRequestTerminator()
            return (
                UIActionCoordinator(handlers: recorder.handlers, terminator: terminator),
                recorder,
                terminator
            )
        }

        private func prepareKeepOffline(
            _ coordinator: UIActionCoordinator,
            entries: [SelectionEntry],
            capacity: DiskCapacity? = nil,
            estimate: PinnableEstimate? = nil
        ) -> ActionScreen {
            let pinnable = KeepOfflineSelection.split(entries).pinnable
            return coordinator.prepare(
                identifier: ActionIdentifier.keepOffline.rawValue,
                entries: entries,
                capacity: capacity ?? roomyDisk,
                estimate: estimate
                    ?? PinnableEstimate(
                        byteCount: pinnable.compactMap(\.byteCount).reduce(0, +),
                        itemCount: pinnable.count
                    )
            )
        }

        // MARK: - AC6

        /// Keep Offline on a Workspace-only selection: nothing scheduled, nothing enqueued, and
        /// the sheet **names the skipped doc**.
        ///
        /// The name is the load-bearing assertion. "No download happened" is equally true of a
        /// handler that does nothing at all, so a test asserting only that would pass against one.
        func testKeepOfflineOnAWorkspaceOnlySelectionSchedulesNothingAndNamesTheDoc() {
            let (coordinator, recorder, terminator) = make()
            let screen = prepareKeepOffline(
                coordinator,
                entries: [entry("Q3 plan", isWorkspaceDoc: true, bytes: nil)]
            )

            guard case let .nothingToKeepOffline(names, covered) = screen else {
                return XCTFail("expected the explanation sheet, got \(screen)")
            }
            XCTAssertEqual(names, ["Q3 plan"], "the sheet names the doc it skipped")
            XCTAssertEqual(covered, 0)

            coordinator.acknowledge()

            XCTAssertEqual(recorder.scheduledCount, 0, "no download scheduled")
            XCTAssertEqual(
                terminator.terminations,
                [.completed],
                "R11 — nothing failed, so this completes rather than cancelling; a cancel would "
                    + "invite Finder to draw its own error over our sheet"
            )
        }

        /// The control for the assertion above: the same coordinator and the same recorder *do*
        /// schedule when the selection contains something pinnable, so "zero" is a measurement.
        func testTheSameCoordinatorSchedulesWhenThereIsSomethingToPin() {
            let (coordinator, recorder, terminator) = make()
            let screen = prepareKeepOffline(coordinator, entries: [entry("master.wav")])
            guard case .keepOfflineScheduling = screen else {
                return XCTFail("expected the scheduling screen, got \(screen)")
            }
            coordinator.confirm()
            XCTAssertEqual(recorder.scheduledCount, 1)
            XCTAssertEqual(terminator.terminations, [.completed])
        }

        /// A mixed selection pins the blob members and names the docs in the same sheet (R11).
        func testAMixedSelectionSchedulesTheBlobsAndStillNamesTheDocs() {
            let (coordinator, recorder, _) = make()
            let screen = prepareKeepOffline(
                coordinator,
                entries: [
                    entry("Q3 plan", isWorkspaceDoc: true, bytes: nil),
                    entry("master.wav"),
                ]
            )
            guard case let .keepOfflineScheduling(_, names) = screen else {
                return XCTFail("expected the scheduling screen, got \(screen)")
            }
            XCTAssertEqual(names, ["Q3 plan"])
            coordinator.confirm()
            XCTAssertEqual(recorder.scheduled, [["master.wav"]])
        }

        // MARK: - AC9 / AC15

        /// The view model carries the figures, asserted by equality against the estimate rather
        /// than by screenshot. **There is no route branch**: no plist pre-flight exists for a
        /// custom action, so every invocation comes through here.
        func testTheWarnPathHandsTheViewTheRealFigures() {
            let (coordinator, _, _) = make()
            let estimate = PinnableEstimate(byteCount: 6_000_000_000, itemCount: 2_410)
            let screen = prepareKeepOffline(
                coordinator,
                entries: [entry("Field recordings", bytes: 6_000_000_000)],
                capacity: DiskCapacity(freeBytes: 176_000_000_000, totalBytes: 512_000_000_000),
                estimate: estimate
            )
            guard case let .keepOfflineConfirmation(model, _) = screen else {
                return XCTFail("expected a confirmation, got \(screen)")
            }
            XCTAssertEqual(model.decision, .warn)
            XCTAssertEqual(model.byteCount, estimate.byteCount)
            XCTAssertEqual(model.itemCount, estimate.itemCount)
            XCTAssertEqual(model.freeSpaceNow, 176_000_000_000)
            XCTAssertEqual(model.freeSpaceAfter, 176_000_000_000 - 6_000_000_000)
            XCTAssertEqual(model.totalCapacity, 512_000_000_000)
            XCTAssertEqual(model.itemName, "Field recordings", "a single item is named")
            XCTAssertTrue(model.isExact)
        }

        /// AC15 — a 3,000-item selection of individually-small items crosses the warn threshold
        /// even though no single item would carry `needsPinPreflight`.
        func testAThousandsOfItemsSelectionReachesTheWarnScreen() {
            let (coordinator, _, _) = make()
            let entries = (0..<3_000).map { entry("clip-\($0).wav", bytes: 20_000_000) }
            let screen = prepareKeepOffline(coordinator, entries: entries)
            guard case let .keepOfflineConfirmation(model, _) = screen else {
                return XCTFail("expected a confirmation, got \(screen)")
            }
            XCTAssertEqual(model.itemCount, 3_000)
            XCTAssertEqual(model.byteCount, 60_000_000_000)
            XCTAssertNil(model.itemName, "a multi-item selection has no one name to use")
        }

        /// An inexact figure travels into the view so the copy can say "at least" rather than
        /// presenting a floor as a total.
        func testAnInexactEstimateReachesTheView() {
            let (coordinator, _, _) = make()
            let screen = prepareKeepOffline(
                coordinator,
                entries: [entry("Archive", bytes: nil)],
                estimate: PinnableEstimate(byteCount: 6_000_000_000, itemCount: 1, isExact: false)
            )
            guard case let .keepOfflineConfirmation(model, _) = screen else {
                return XCTFail("expected a confirmation, got \(screen)")
            }
            XCTAssertFalse(model.isExact)
        }

        // MARK: - AC10

        /// Over the block threshold: nothing scheduled, and the "Not enough room" state carries
        /// both real figures.
        func testTheBlockPathSchedulesNothingEvenIfConfirmIsCalled() {
            let (coordinator, recorder, terminator) = make()
            let screen = prepareKeepOffline(
                coordinator,
                entries: [entry("Field recordings", bytes: 41_800_000_000)],
                capacity: DiskCapacity(freeBytes: 12_000_000_000, totalBytes: 512_000_000_000),
                estimate: PinnableEstimate(byteCount: 41_800_000_000, itemCount: 2_410)
            )
            guard case let .keepOfflineBlocked(model) = screen else {
                return XCTFail("expected the blocked state, got \(screen)")
            }
            XCTAssertEqual(model.byteCount, 41_800_000_000)
            XCTAssertEqual(model.freeSpaceNow, 12_000_000_000)
            XCTAssertLessThan(model.freeSpaceAfter, 0)

            // Even a confirm — a stray double-click, a keyboard default — must schedule nothing:
            // the refusal happens before anything is held pending, not at the button.
            coordinator.confirm()
            XCTAssertEqual(recorder.scheduledCount, 0)
            XCTAssertEqual(terminator.terminations.count, 1)
        }

        // MARK: - AC11 / AC14

        /// Cancelling schedules nothing and terminates with `FPUIErrorDomain` /
        /// `FPUIExtensionErrorCodeUserCancelled` — the one place `cancelRequest(withError:)` is
        /// used, because it is the one place the user genuinely cancelled.
        ///
        /// Asserted **alongside a confirmed path in the same test that did enqueue one**, so
        /// "unchanged" cannot pass against a coordinator that never schedules anything.
        func testCancellingSchedulesNothingWhileConfirmingSchedules() {
            let (cancelling, cancelRecorder, cancelTerminator) = make()
            _ = prepareKeepOffline(cancelling, entries: [entry("master.wav")])
            cancelling.cancel()
            XCTAssertEqual(cancelRecorder.scheduledCount, 0)
            XCTAssertEqual(
                cancelTerminator.terminations,
                [
                    .cancelled(
                        domain: ActionRequestError.domain,
                        code: ActionRequestError.userCancelledCode
                    )
                ]
            )

            let (confirming, confirmRecorder, confirmTerminator) = make()
            _ = prepareKeepOffline(confirming, entries: [entry("master.wav")])
            confirming.confirm()
            XCTAssertEqual(
                confirmRecorder.scheduledCount,
                1,
                "the control: the same code path does schedule when confirmed"
            )
            XCTAssertEqual(confirmTerminator.terminations, [.completed])
        }

        /// AC14 — exactly one termination per request, whatever is called afterwards. A view that
        /// fires its dismissal twice, or a cancel arriving after a confirm, must not produce a
        /// second `completeRequest`.
        func testEveryPathTerminatesExactlyOnce() {
            for finish in ["confirm", "cancel", "acknowledge"] {
                let (coordinator, _, terminator) = make()
                _ = prepareKeepOffline(coordinator, entries: [entry("master.wav")])
                switch finish {
                case "confirm": coordinator.confirm()
                case "cancel": coordinator.cancel()
                default: coordinator.acknowledge()
                }
                // Everything the UI could plausibly send afterwards.
                coordinator.confirm()
                coordinator.cancel()
                coordinator.acknowledge()
                XCTAssertEqual(terminator.terminations.count, 1, finish)
            }
        }

        /// A cancel arriving after a confirm must not schedule the selection a second time
        /// either — the pending set is taken, not read.
        func testASecondConfirmDoesNotScheduleTwice() {
            let (coordinator, recorder, _) = make()
            _ = prepareKeepOffline(coordinator, entries: [entry("master.wav")])
            coordinator.confirm()
            coordinator.confirm()
            XCTAssertEqual(recorder.scheduledCount, 1)
        }

        // MARK: - Routing

        /// The three fire-and-forget identifiers are never served here, and neither is anything
        /// this product did not mint. R5's receiver split is the only thing keeping that true, so
        /// it is asserted rather than assumed.
        func testTheUIExtensionRefusesIdentifiersItDoesNotReceive() {
            for identifier in ActionIdentifier.allCases
            where identifier.receiver == .fileProviderExtension {
                let (coordinator, _, _) = make()
                let screen = coordinator.prepare(
                    identifier: identifier.rawValue,
                    entries: [],
                    capacity: roomyDisk,
                    estimate: .empty
                )
                guard case .failure = screen else {
                    return XCTFail("\(identifier.rawValue) must not be served here: \(screen)")
                }
            }

            let (coordinator, _, _) = make()
            guard
                case .failure = coordinator.prepare(
                    identifier: "com.example.notOurs",
                    entries: [],
                    capacity: roomyDisk,
                    estimate: .empty
                )
            else { return XCTFail("an unknown identifier must fail") }
        }

        /// Export and Resolve Conflict route to their callees. Those features are unbuilt, so what
        /// is asserted is the hand-off — the identifier reaching the right closure — not what the
        /// sheet contains.
        func testTheDelegatedActionsReachTheirHandlers() {
            for identifier in [ActionIdentifier.exportCopy, .resolveConflict] {
                var received: [NSFileProviderItemIdentifier] = []
                let terminator = RecordingRequestTerminator()
                let handlers = UIActionHandlers(
                    schedulePin: { _ in },
                    presentExport: { received = $0 },
                    presentConflict: { received = $0 }
                )
                let coordinator = UIActionCoordinator(handlers: handlers, terminator: terminator)
                let screen = coordinator.prepare(
                    identifier: identifier.rawValue,
                    entries: [entry("thing")],
                    capacity: roomyDisk,
                    estimate: .empty
                )
                XCTAssertEqual(screen, .delegated(identifier))
                XCTAssertEqual(received.map(\.rawValue), ["gdrive:d:myDrive:thing"])
                XCTAssertTrue(terminator.terminations.isEmpty, "the callee decides when to finish")
            }
        }
    }
#endif
