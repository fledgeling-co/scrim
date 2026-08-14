#if SCRIM_PIN_SPIKE

    import FileProvider
    import Foundation

    /// Arm A — the declarative reading.
    ///
    /// Mark the pinned root `.downloadEagerlyAndKeepDownloaded`, leave every descendant
    /// `.inherited`, keep the authoritative pin set in our own store, and **own no recursion**.
    /// `claude-local.md` §2.2: "you never own a recursion, so you cannot starve a thread pool or
    /// blow memory on a deep hierarchy."
    ///
    /// **This type holds no download-requesting seam.** Not as an oversight and not as discipline —
    /// as the arm. Issuing a request would make it Arm B with extra steps, and the comparison would
    /// measure two versions of the same thing. There is nothing here to call, so a test asserting
    /// "Arm A issues no request" is asserting a property of the type rather than of the code path a
    /// run happened to take.
    ///
    /// Q4 settled the shape of the answer: `contentPolicy` is a readonly property on
    /// `NSFileProviderItem`, not a setter. There is no "set the policy" call — the extension
    /// *answers* it on every item it returns, so there is no re-assertion pass and no
    /// `changes.list` refresh to survive.
    public final class SpikeArmA: @unchecked Sendable {
        private let store: SpikeStore
        private let manifest: SpikeCorpusManifest
        /// The item the run pins. Everything under it answers `.inherited`.
        public let pinRootIdentifier: String

        public init(store: SpikeStore, manifest: SpikeCorpusManifest) {
            self.store = store
            self.manifest = manifest
            pinRootIdentifier = manifest.rootIdentifier
        }

        /// The whole arm. Called by the extension for every item it vends while the spike domain is
        /// pinned.
        ///
        /// `.inherited` for everything below is the header's own default — "This is the default
        /// policy on every item other than the root" — so answering it is answering what the system
        /// would assume anyway. That is deliberate: an arm that hand-marked each descendant eager
        /// would be a recursion wearing a policy's clothes.
        public func contentPolicy(for identifier: String) -> NSFileProviderContentPolicy {
            identifier == pinRootIdentifier ? .downloadEagerlyAndKeepDownloaded : .inherited
        }

        /// R7 — the pin set, in our store, before the policy is answered for anything.
        ///
        /// Recorded as `pending` rather than as `materialized`: the arm asserts an intent, and only
        /// the system's materialized set may promote a row. Writing `materialized` here is exactly
        /// the store-witnessed reset the AC2 defect describes.
        public func establishPinSet(at now: Date = Date()) throws {
            for folder in manifest.folderIdentifiers {
                try store.upsert(
                    SpikeItemRecord(
                        identifier: folder,
                        parentIdentifier: manifest.parents[folder],
                        isFolder: true,
                        byteSize: 0,
                        state: .pending,
                        updatedAt: now
                    )
                )
            }
            for blob in manifest.blobIdentifiers {
                try store.upsert(
                    SpikeItemRecord(
                        identifier: blob,
                        parentIdentifier: manifest.parents[blob],
                        isFolder: false,
                        byteSize: manifest.byteSizes[blob] ?? 0,
                        state: .pending,
                        updatedAt: now
                    )
                )
            }
            // R10 — Workspace-native rows are terminal on arrival and counted separately. They are
            // a fact about the file, not a failure of the arm.
            for native in manifest.workspaceNativeIdentifiers {
                try store.upsert(
                    SpikeItemRecord(
                        identifier: native,
                        parentIdentifier: manifest.parents[native],
                        isFolder: false,
                        byteSize: 0,
                        state: .skippedWorkspaceNative,
                        updatedAt: now
                    )
                )
            }
        }

        /// The system materialized these; promote the rows. Called from the host-side witness, so
        /// the promotion follows the system's account rather than ours.
        public func recordMaterialized(_ identifiers: Set<String>, at now: Date = Date()) throws {
            for identifier in identifiers {
                guard let record = try store.item(identifier) else { continue }
                guard !record.state.isTerminal else { continue }
                if record.state == .pending {
                    try store.transition(identifier, to: .inFlight, at: now)
                }
                try store.transition(identifier, to: .materialized, at: now)
            }
        }

        /// AC9 — answered by a `SUM`, never by walking anything.
        public func pinSetByteTotal() throws -> Int64 { try store.pinSetByteTotal() }

        /// R14 — what an arm can and cannot feed a progress surface, as a value rather than as
        /// prose in the decision document.
        public func progressSignals() -> SpikeProgressSignals {
            SpikeProgressSignals(
                arm: .declarative,
                // Q2: `globalProgress(for:)` is domain-wide and additive. It advances; it cannot be
                // scoped to a root, so it is not a per-root signal.
                globalProgressAdvances: .deviceMeasured,
                perRootCompletionFraction: .no(
                    "globalProgress is domain-wide and additive (Q2); the arm owns no per-item "
                        + "schedule, so the only per-root counter available is our own store's, "
                        + "promoted from the system's materialized set"
                ),
                preflightByteTotal: .yes(
                    "SUM(byte_size) over the pin set, which the arm persists before pinning (R7)"
                ),
                perItemDownloadTransitions: .notRecorded(
                    "isDownloading/isDownloaded are ignored on a replicated extension — the header "
                        + "says they \"can be inferred from the result of calls to "
                        + "fetchContentsForItemWithIdentifier\", so an arm measured through them "
                        + "reports the same non-signal whatever it did (R14)"
                )
            )
        }
    }

    /// R14's answer shape. Deliberately a small closed set: "we did not measure it" and "the
    /// platform does not report it" are different findings and a boolean cannot hold both.
    public enum SpikeSignalAvailability: Codable, Sendable, Equatable {
        case yes(String)
        case no(String)
        /// Observable in principle, but only from a registered domain on a device.
        case deviceMeasured
        /// Deliberately not recorded, with the reason. R14's third clause.
        case notRecorded(String)
    }

    public struct SpikeProgressSignals: Codable, Sendable, Equatable {
        public var arm: SpikeArm
        public var globalProgressAdvances: SpikeSignalAvailability
        public var perRootCompletionFraction: SpikeSignalAvailability
        public var preflightByteTotal: SpikeSignalAvailability
        public var perItemDownloadTransitions: SpikeSignalAvailability
    }

#endif
