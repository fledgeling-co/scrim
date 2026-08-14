#if canImport(FileProvider)
    import FileProvider
    import Foundation

    /// What the pre-flight view renders (R25, R28), with real figures rather than a static
    /// warning.
    ///
    /// Every number here is measured, not predicted. `isExact` travels with them because a floor
    /// presented as a total is a false claim in the one place this product makes a numeric
    /// promise.
    public struct PinPreflightModel: Sendable, Equatable {
        public let decision: PinPreflightDecision
        /// Named when a single item was selected — "Keep “Field recordings” offline?" — and nil
        /// for a multi-item selection, which has no one name to use.
        public let itemName: String?
        public let byteCount: Int64
        public let itemCount: Int
        /// Can be negative on a block, and the copy says so rather than clamping: "0 B free"
        /// reads as tight where the true statement is "it does not fit".
        public let freeSpaceAfter: Int64
        public let freeSpaceNow: Int64
        public let totalCapacity: Int64
        public let isExact: Bool
    }

    /// What the FileProviderUI controller presents. One case per path that can be reached, so a
    /// path with no screen is a compile error rather than a blank sheet.
    public enum ActionScreen: Sendable, Equatable {
        /// R11 — the selection contained nothing that can be pinned. Carries the doc names,
        /// because "no download happened" is equally true of a handler that does nothing at all.
        case nothingToKeepOffline(skippedDocumentNames: [String], alreadyCoveredCount: Int)
        /// Below the warn threshold: feedback while the work is scheduled.
        case keepOfflineScheduling(PinPreflightModel, skippedDocumentNames: [String])
        /// A3 warn — asks, with both real figures.
        case keepOfflineConfirmation(PinPreflightModel, skippedDocumentNames: [String])
        /// A3 block — refuses before scheduling anything (R28).
        case keepOfflineBlocked(PinPreflightModel)
        /// Feedback after handing the URL to the host.
        case openedInDrive(itemName: String)
        /// The callee presents its own sheet; this feature routed to it (SCR-0011, SCR-0017).
        case delegated(ActionIdentifier)
        /// A user-visible error, presented by us. Terminating with
        /// `cancelRequest(withError:)` here would invite Finder to draw its own alert over this
        /// one (Q10), so the failure paths complete instead — see `acknowledge()`.
        case failure(message: String)
    }

    /// The UI-bearing callees this feature does not own.
    ///
    /// Closures for the same reason `ActionHandlers` uses them: SCR-0011 and SCR-0017 will declare
    /// their own types, and declaring `ExportPresenting` here would be the first of two.
    public struct UIActionHandlers: Sendable {
        /// Records durable intent for the items the user confirmed. It does **not** write the pin
        /// set — that is SCR-0019's, and this spec deliberately owns only the gate in front of it.
        public var schedulePin: @Sendable ([SelectionEntry]) -> Void
        public var presentExport: @Sendable ([NSFileProviderItemIdentifier]) -> Void
        public var presentConflict: @Sendable ([NSFileProviderItemIdentifier]) -> Void

        public init(
            schedulePin: @escaping @Sendable ([SelectionEntry]) -> Void,
            presentExport: @escaping @Sendable ([NSFileProviderItemIdentifier]) -> Void,
            presentConflict: @escaping @Sendable ([NSFileProviderItemIdentifier]) -> Void
        ) {
            self.schedulePin = schedulePin
            self.presentExport = presentExport
            self.presentConflict = presentConflict
        }
    }

    /// What `prepare(forAction:itemIdentifiers:)` decides, and how the request ends.
    ///
    /// The view controller is a shell around this: it hosts whatever `ActionScreen` comes back and
    /// forwards the user's answer. Everything worth asserting therefore runs under `swift test`,
    /// which matters because the system instantiating an `FPUIActionExtensionViewController` at
    /// all needs a registered domain and cannot be exercised here.
    ///
    /// **Termination happens exactly once**, and which method is used is a decision rather than a
    /// convenience:
    ///
    /// - `completeRequest()` for success, for R11's explanation, and for a **presented failure**.
    ///   Nothing failed in the first two — the user asked and we answered — and in the third we
    ///   have already shown the error ourselves, so returning one as well invites a second system
    ///   alert over our sheet (Q10).
    /// - `cancelRequest(withError:)` only for a genuine user cancellation, carrying
    ///   `FPUIErrorDomain` / `FPUIExtensionErrorCodeUserCancelled`, and leaving nothing scheduled.
    public final class UIActionCoordinator: @unchecked Sendable {
        private let handlers: UIActionHandlers
        private let terminator: ActionRequestTerminating
        private let lock = NSLock()
        private var hasTerminated = false
        /// What a confirmation would schedule, held between `prepare` and the user's answer.
        private var pendingPin: [SelectionEntry] = []

        public init(handlers: UIActionHandlers, terminator: ActionRequestTerminating) {
            self.handlers = handlers
            self.terminator = terminator
        }

        /// Whether the request has already ended. Read by a caller that wants to replace the
        /// screen with better figures (SCR-0019 R26) and must not redraw a sheet the user has
        /// already answered.
        public var isFinished: Bool {
            lock.lock()
            defer { lock.unlock() }
            return hasTerminated
        }

        /// The screen to present. Never terminates on its own: the header asks for feedback on
        /// every action, so even the paths with nothing to decide show something first.
        public func prepare(
            identifier: String,
            entries: [SelectionEntry],
            capacity: DiskCapacity,
            estimate: PinnableEstimate
        ) -> ActionScreen {
            guard let action = ActionIdentifier(rawValue: identifier),
                action.receiver == .fileProviderUIExtension
            else {
                return .failure(
                    message: "Scrim's Finder extension cannot perform “\(identifier)”."
                )
            }

            switch action {
            case .keepOffline:
                return prepareKeepOffline(entries: entries, capacity: capacity, estimate: estimate)
            case .openInDrive:
                // Resolution and the `open` call belong to the controller, which holds the store
                // and the extension context; this coordinator sees the outcome through
                // `openInDriveFinished`.
                return .delegated(.openInDrive)
            case .exportCopy:
                handlers.presentExport(entries.map(\.identifier))
                return .delegated(.exportCopy)
            case .resolveConflict:
                handlers.presentConflict(entries.map(\.identifier))
                return .delegated(.resolveConflict)
            case .freeUpSpace, .retryFailed, .copyDriveLink:
                // Unreachable: those three are declared in the other bundle, so the system never
                // hands them to this process. Stated rather than assumed, because the receiver
                // split is the only thing keeping it true.
                return .failure(
                    message: "Scrim's Finder extension cannot perform “\(identifier)”."
                )
            }
        }

        private func prepareKeepOffline(
            entries: [SelectionEntry],
            capacity: DiskCapacity,
            estimate: PinnableEstimate
        ) -> ActionScreen {
            let selection = KeepOfflineSelection.split(entries)
            guard !selection.hasNothingToSchedule else {
                // R11 — no download is attempted and no command is enqueued. The sheet names the
                // docs it skipped so the user learns something about Drive rather than watching
                // nothing happen.
                return .nothingToKeepOffline(
                    skippedDocumentNames: selection.skippedDocumentNames,
                    alreadyCoveredCount: selection.alreadyCovered.count
                )
            }

            let decision = PinPreflight.decide(
                pinnable: estimate,
                freeSpace: capacity.freeBytes
            )
            let model = PinPreflightModel(
                decision: decision,
                itemName: selection.pinnable.count == 1 ? selection.pinnable[0].filename : nil,
                byteCount: estimate.byteCount,
                itemCount: estimate.itemCount,
                freeSpaceAfter: PinPreflight.freeSpaceAfter(
                    pinnable: estimate,
                    freeSpace: capacity.freeBytes
                ),
                freeSpaceNow: capacity.freeBytes,
                totalCapacity: capacity.totalBytes,
                isExact: estimate.isExact
            )

            switch decision {
            case .block:
                // R28 — refused before anything is scheduled, so nothing is held pending.
                pendingPin = []
                return .keepOfflineBlocked(model)
            case .warn:
                pendingPin = selection.pinnable
                return .keepOfflineConfirmation(
                    model,
                    skippedDocumentNames: selection.skippedDocumentNames
                )
            case .proceed:
                pendingPin = selection.pinnable
                return .keepOfflineScheduling(
                    model,
                    skippedDocumentNames: selection.skippedDocumentNames
                )
            }
        }

        /// The user confirmed, or the scheduling path finished showing its feedback.
        public func confirm() {
            let toSchedule = takePending()
            if !toSchedule.isEmpty { handlers.schedulePin(toSchedule) }
            terminateOnce { $0.completeRequest() }
        }

        /// The user cancelled. R23/AC11 — nothing scheduled, nothing enqueued, the pin set
        /// untouched. The pending selection is dropped before the terminator runs so a
        /// re-entrant call cannot schedule it afterwards.
        public func cancel() {
            _ = takePending()
            terminateOnce { $0.cancelRequest(withError: ActionRequestError.userCancelled) }
        }

        /// The user dismissed something that was not a decision — R11's explanation, the blocked
        /// state, or a failure we already presented. Completes, for the reason in the type's
        /// documentation.
        public func acknowledge() {
            _ = takePending()
            terminateOnce { $0.completeRequest() }
        }

        /// Open in Google Drive came back from the host. `success == false` is a refused
        /// `openURL`, which R22 requires be shown rather than swallowed.
        public func openInDriveFinished(success: Bool, itemName: String) -> ActionScreen {
            success
                ? .openedInDrive(itemName: itemName)
                : .failure(
                    message: "macOS would not open the Drive page for “\(itemName)”."
                )
        }

        private func takePending() -> [SelectionEntry] {
            lock.lock()
            defer { lock.unlock() }
            let pending = pendingPin
            pendingPin = []
            return pending
        }

        private func terminateOnce(_ body: (ActionRequestTerminating) -> Void) {
            lock.lock()
            if hasTerminated {
                lock.unlock()
                return
            }
            hasTerminated = true
            lock.unlock()
            body(terminator)
        }
    }

    /// The volume figures the pre-flight compares against. Read where the pin will land, not from
    /// the boot volume by assumption.
    public struct DiskCapacity: Sendable, Equatable {
        public let freeBytes: Int64
        public let totalBytes: Int64

        public init(freeBytes: Int64, totalBytes: Int64) {
            self.freeBytes = freeBytes
            self.totalBytes = totalBytes
        }

        /// `volumeAvailableCapacityForImportantUsageKey` is the figure macOS itself uses to decide
        /// whether a download can proceed — it counts space reclaimable by purging caches, where
        /// `volumeAvailableCapacityKey` does not, and using the smaller number would refuse pins
        /// the system would happily have allowed.
        public static func measure(at url: URL) -> DiskCapacity? {
            guard
                let values = try? url.resourceValues(forKeys: [
                    .volumeAvailableCapacityForImportantUsageKey,
                    .volumeTotalCapacityKey,
                ]),
                let free = values.volumeAvailableCapacityForImportantUsage,
                let total = values.volumeTotalCapacity
            else { return nil }
            return DiskCapacity(freeBytes: free, totalBytes: Int64(total))
        }
    }
#endif
