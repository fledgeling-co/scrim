#if SCRIM_PIN_SPIKE

    import Foundation

    /// R5/AC2 — the two-phase reset, and the start state a run refuses to begin without.
    ///
    /// **Why it is two-phase.** `evictItem` on the root makes every directory dataless, and
    /// `NSFileProviderReplicatedExtension.h` states the system "may drop items whose parent isn't
    /// materialized, to avoid unnecessary disk usage". A fully-evicted tree can therefore leave the
    /// system with no already-enumerated subtree at all — and Arm A then returns exactly the null
    /// result Q1 predicts, **for the wrong reason**: nothing to fill, rather than a policy that does
    /// not fill. A broken experiment reading as a confirmed finding is the single worst outcome
    /// available here.
    ///
    /// So: clear the policy, evict the root, then re-establish the folder skeleton with
    /// `requestDownloadForItem` per folder — which the header documents as "a materialization of the
    /// directory one level down only. All the children of the directory will remain dataless."
    ///
    /// **The cost is stated, not hidden.** Neither arm's wall clock then includes discovery, which
    /// understates Arm B, whose real shipping cost includes a discovery pass this comparison
    /// excludes. `SpikeRunRecord.standingCaveats` carries that on every record.
    public struct SpikeReset: Sendable {
        private let manifest: SpikeCorpusManifest
        private let evicter: SpikeEvicting
        private let downloadRequester: SpikeDownloadRequesting
        private let witness: SpikeMaterializedSetObserving
        private let ledger: SpikeQuotaLedger

        public init(
            manifest: SpikeCorpusManifest,
            evicter: SpikeEvicting,
            downloadRequester: SpikeDownloadRequesting,
            witness: SpikeMaterializedSetObserving,
            ledger: SpikeQuotaLedger
        ) {
            self.manifest = manifest
            self.evicter = evicter
            self.downloadRequester = downloadRequester
            self.witness = witness
            self.ledger = ledger
        }

        /// Runs the sequence and returns the state a run may or may not start from.
        ///
        /// The pin's `contentPolicy` is cleared before the evict by construction: this type is only
        /// called with the spike domain's policy answer already back at `.downloadLazily`, because
        /// an eagerly-pinned root makes every descendant a `nonEvictable` blocker and `evictItem`
        /// fails `nonEvictableChildren` (SCR-0016 clause 11 states the same ordering for Free Up
        /// Space). `policyCleared` records that the caller did it.
        public func perform(
            policyCleared: Bool,
            clock: @Sendable () -> Date = { Date() }
        ) async -> SpikeStartState {
            let began = clock()

            var evictSucceeded = false
            var failureDescription: String?
            if !policyCleared {
                failureDescription =
                    "the pin's contentPolicy was not cleared to .downloadLazily before evicting; "
                    + "an eagerly-pinned root makes every descendant a nonEvictable blocker"
            } else {
                do {
                    try await evicter.evict(identifier: manifest.rootIdentifier)
                    evictSucceeded = true
                } catch let failure as SpikeEvictionFailure {
                    failureDescription =
                        "\(failure.domain) \(failure.code.map(String.init) ?? "?"): "
                        + "\(failure.message)"
                        + (failure.nonEvictableChildren.isEmpty
                            ? ""
                            : " — blockers: \(failure.nonEvictableChildren.joined(separator: ", "))")
                } catch {
                    failureDescription = String(describing: error)
                }
            }

            // Phase two runs regardless, so a failed reset still produces an observed start state
            // to record. The verdict refuses the run on the evict failure; it does not need the
            // observation to be missing as well.
            if evictSucceeded {
                for folder in manifest.folderIdentifiers.sorted() {
                    do {
                        try await downloadRequester.requestDownload(identifier: folder)
                        // One level down only, per the header — an enumeration, so it prices as a
                        // list rather than as a download.
                        ledger.record(.filesList)
                    } catch let throttle as SpikeThrottleError {
                        ledger.recordThrottle(
                            status: throttle.status,
                            reason: throttle.reason,
                            operation: .filesList
                        )
                    } catch {
                        // A folder that will not materialize shows up as a short skeleton, which
                        // the verdict already refuses. Swallowing it here and letting the count
                        // speak keeps one place deciding whether a run may start.
                        continue
                    }
                }
            }

            let observed: SpikeMaterializationSample
            do {
                let observation = try await witness.observeMaterializedSet(
                    scope: manifest.folderIdentifiers.union(manifest.blobIdentifiers)
                )
                observed = SpikeMaterializationSample(
                    at: observation.observedAt,
                    folders: observation.identifiers.intersection(manifest.folderIdentifiers).count,
                    blobs: observation.identifiers.intersection(manifest.blobIdentifiers).count
                )
            } catch {
                // No witness is not "a clean tree". It is a zero-folder observation, which the
                // verdict refuses as a short skeleton.
                observed = SpikeMaterializationSample(at: clock(), folders: 0, blobs: 0)
                if failureDescription == nil {
                    failureDescription =
                        "materialized-set observation failed: \(String(describing: error))"
                    evictSucceeded = false
                }
            }

            return SpikeStartState(
                sample: observed,
                expectedFolders: manifest.folderCount,
                evictSucceeded: evictSucceeded,
                evictFailureDescription: failureDescription,
                resetDuration: clock().timeIntervalSince(began)
            )
        }

        /// The one predicate a driver asks before starting a clock. Kept here rather than inline at
        /// a call site so "may this run start" has a single answer, and so a run that must not
        /// start cannot be started by a caller that forgot one of the three conditions.
        public static func mayStart(_ state: SpikeStartState, manifest: SpikeCorpusManifest) -> Bool {
            state.evictSucceeded
                && state.sample.folders == manifest.folderCount
                && state.sample.blobs == 0
        }
    }

#endif
