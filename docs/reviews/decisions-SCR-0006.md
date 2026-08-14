# Decisions — SCR-0006 open questions

**Date:** 2026-08-15
**Spec:** `docs/specs/spec-SCR-0006.md`
**This file only.** Decisions and the spec text that records them. The spec itself is not edited here.

None of the five waits on a human, a later spec, or an experiment nobody has scheduled. Two were already settled elsewhere the same day and not struck in this spec. Where a question was framed as a measurement or a closed taxonomy, the right question is answered instead.

**First-party sources (not `docs/deep-research/`):**

- Shipping SDK `MacOSX26.5.sdk` (`xcrun --sdk macosx --show-sdk-path` → `/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk`), headers dated in-tree:
  - `FileProvider.framework/Headers/NSFileProviderReplicatedExtension.h`
  - `FileProvider.framework/Headers/NSFileProviderError.h`
  - `FileProvider.framework/Headers/NSFileProviderDefines.h`
  - `FileProvider.framework/Headers/NSFileProviderManager.h`
- Google Drive, retrieved 2026-08-15:
  - [Download and export files](https://developers.google.com/workspace/drive/api/guides/manage-downloads) (updated 2026-08-10)
  - [REST Resource: files](https://developers.google.com/workspace/drive/api/reference/rest/v3/files) (updated 2026-07-14) and the Drive v3 discovery document
  - [Usage limits](https://developers.google.com/workspace/drive/api/guides/limits) (updated 2026-07-31)

---

## Already settled elsewhere (2026-08-15)

**Q4 is SCR-0012's.** `docs/specs/spec-SCR-0012.md` Decisions, same day:

> Does QuickLook on a dataless item force materialization? Out of scope here, and not a blocker. If a device check later shows Space-bar or column-view preview calling `fetchContents`, that is a SCR-0006 load-profile fact, not a thumbnail-scheduler one.

`docs/reviews/review-SCR-0012.md` Job 2 adds that a custom QuickLook extension to dodge a possible materialization is the thing that brief put out of scope. This spec still lists Q4 as open and still says "the finding belongs to SCR-0012". Both are stale.

**Q3 is already treated as closed by SCR-0019.** `spec-SCR-0019.md` clause 19 leaves `NSExtensionFileProviderDownloadPipelineDepth` (this spec's clause 13) untouched and puts its own fill bound above it. It does not reopen the number.

---

## Q1 — Partial content fetching

**Decision.** Do not implement `NSFileProviderPartialContentFetching` or `NSFileProviderIncrementalContentFetching`. Both stay out of scope. Do not run a MIME-type corpus audit. Do not add HTTP `Range` on this path.

The question as written is the wrong one. It asks which Drive MIME types are read partially and whether `alt=media` honours `Range` well enough for Apple's alignment contract. The question that decides the architecture is: does this feature need either optional protocol in order to ship `fetchContents`? No.

**Reasoning.** The header already answers the fallback, and it is not a research claim:

> Download the requested extent of an item for the given identifier and return it via the completion handler.  If this protocol is not implemented the system defaults to fetchContentsForItemWithIdentifier. (`NSFileProviderReplicatedExtension.h` L1222–1223)

The same header lets a partial implementation return the entire item:

> The implementation can provide any properly aligned range that covers the requested range (including the entire item). (`L1229–1230`)

So a MIME audit cannot change the design. The consumers that issue a POSIX read of part of a file get a full materialization through the fallback; the consumers that clone or go through file coordination request the whole file anyway. That is a speed cost on large media, not a correctness hole in `ContentFetcher`.

Drive's current download guide (2026-08-10) does document byte-range GETs on blob `files.get?alt=media`:

> Partial download involves downloading only a specified portion of a file. You can specify the portion of the file you want to download by using a byte range with the `Range` header. For example: `Range: bytes=500-999`

> **Note:** Partial downloads are not supported while exporting Google Workspace documents.

Workspace export never reaches this path (clause 15). Range support is therefore real for the blobs this feature fetches, and still not a reason to build the protocol: Apple's alignment is a power of two and "should not be expected to be stable across reboots" (`L1234–1235`). A later partial implementation would take `aligningTo` from the call, request an aligned superset (or the whole file), and place those bytes at the requested offset (`L1247–1249`). None of that belongs in this feature.

`NSFileProviderIncrementalContentFetching` is the same shape of optional: the system already has a local version and may ask for a delta (`L1014–1018`). Not implementing it means the system uses `fetchContents`. Same fallback, same decision.

`requestDownloadForItem(withIdentifier:requestedRange:)` on the manager will invoke the partial method only when the protocol is implemented and the range is not the full-file sentinel (`NSFileProviderManager.h` L561–564). SCR-0019 clause 17 already passes `NSMakeRange(NSNotFound, 0)` for blobs, so pinning does not require the partial protocol either.

**Cost if wrong.** A video player or similar that reads a header and a tail forces a full download of a multi-gigabyte blob. Pipeline depth 4 still caps how many of those run at once. Adding the protocol later does not rewrite the full-file path; it adds a second method that may legally return the whole file.

**Spec edit.**

Replace the whole of **Open question 1**.

Out of scope, first bullet — replace:

> - `NSFileProviderPartialContentFetching` and `NSFileProviderIncrementalContentFetching` — deferred (see Open questions); the system falls back to `fetchContents` when they are not implemented (`NSFileProviderReplicatedExtension.h` L1222–1223).

with:

> - `NSFileProviderPartialContentFetching` and `NSFileProviderIncrementalContentFetching` — not implemented. The system falls back to `fetchContents` (`NSFileProviderReplicatedExtension.h` L1222–1223). Settled 2026-08-15: neither optional protocol is required to ship this feature; a MIME-type or `Range` audit cannot change that.

---

## Q2 — Checksum verification

**Decision.** `md5Checksum` verification stays **off**. Assumption 3 is the decision, not a default waiting on telemetry. No streaming hash on this path. Clause 16 (length) remains the only in-band consistency gate.

The question as written waits on "field telemetry" that does not exist and that nobody has scheduled. The question that decides the architecture is: does `fetchContents` need a content hash to be correct? No.

**Reasoning.** Google's current `files` resource (2026-07-14) and the v3 discovery document:

> Output only. The MD5 checksum for the content of the file. This is only applicable to files with binary content in Google Drive.

That field lives on metadata, not on the `alt=media` byte stream. Clause 8 already records that the media response carries no version of the bytes actually downloaded. Hashing the staged file against the store's `md5Checksum` would fail the race clause 8 accepts (blob changed between the record being written and the bytes arriving) and turn it into a transient retry — fighting the length-check-only rule in clause 16.

A second full pass over a ≥5 GB body is the cost Assumption 3 already named. A streaming hash during the download is cheaper than a second pass and still burns CPU on every byte of every fetch for an integrity property TLS already provides on the transport. Workspace-native items never reach this path (clause 15); their missing checksum is not evidence about the binary path, which Assumption 3 already struck.

SCR-0001 R6 already forbids treating a null checksum as corruption. SCR-0017 uses `md5Checksum` to suppress false conflicts on atomic saves — a different question, already answered there, and not a reason to hash on download.

**Cost if wrong.** A materialized file whose length matches and whose bytes were flipped under TLS. Rare. A streaming-hash flag on `ContentFetcher` can be added later without changing staging, progress, cancellation, or the clause-9 table. The destructive mistake would be classifying a checksum mismatch as `noSuchItem`; that mapping is not on the table and must not be added.

**Spec edit.**

**Assumption 3** — replace the first sentence and drop the "revisit on telemetry" reading. Replacement:

> 3. `md5Checksum` verification is **off**. Verifying costs a second full pass over a multi-gigabyte file (or a streaming hash on every byte) for an integrity property TLS already provides, and length checking (clause 16) is the shipped gate. A hash against the store's `md5Checksum` would also fail the race clause 8 accepts: the `alt=media` body carries no checksum, so a mismatch cannot distinguish corruption from a blob that moved after the record was captured. The earlier rationale also argued that the checksum is absent for the file class most likely to be corrupted by our own code path (Workspace docs) — that argument is struck. Workspace-native items never reach this fetch path at all (clause 15 routes them to `WorkspaceContentProviding` before a byte is requested), so their missing checksum is not evidence about the binary path, exactly as the Context section says.

Replace the whole of **Open question 2**. Clause 16 is unchanged.

---

## Q3 — Pipeline depth

**Decision.** Ship `NSExtensionFileProviderDownloadPipelineDepth` at **4**. Do not block on a sustained-throughput benchmark. 4 is the value, not a starting guess.

The measurement cannot change the architecture. This is the same "do not block" settlement SCR-0012 used for its unmeasured scheduler defaults.

**Reasoning.** The header, not the corpus:

> The system will call fetchContents concurrently if there are multiple outstanding file download requests. The provider can control the concurrency by setting the key NSExtensionFileProviderDownloadPipelineDepth in the Info.plist of the extension to the number of concurrent downloads that the system should create per domain. This number must be between 1 and 128, inclusive. (`NSFileProviderReplicatedExtension.h` L338–341)

> The configuration key is honored starting in macOS 11.0 and iOS 16.0. (`L236`)

It is a plist integer. `ContentFetcher`, staging names, the clause-9 table, and the recovery-notifier do not change at 1, 4, or 128. SCR-0019 clause 19 already builds on clause 13 as written and puts its own outstanding-request bound above this one.

Google's current usage-limits page (2026-07-31): 325,000 quota units per minute per user per project. Per-method: "Read items, such as `files.get`" = 5; "Download items, such as `files.download`" = 200. This path is `files.get?alt=media`. Even at the more expensive 200-unit reading, four concurrent fetches are 800 units if they all start in the same minute — a quarter of one percent of the ceiling. At the 5-unit `files.get` reading the figure is 20. Neither reading makes 4 versus 8 versus 16 a design fork, and neither requires a live-account benchmark before this spec can be planned.

**Cost if wrong.** 4 is too low: column-view or a pin-fill feels serial; the plist moves. 4 is too high: more 429s, already the transient class in clause 9, already bounded by clause 14's 10-second in-extension budget. Neither is a rewrite.

**Spec edit.**

**Clause 13** — no change to the number. Drop the "see Assumption 4" hedge if it is read as "until measured"; the clause already says `4`.

**Assumption 4** — replace with:

> 4. `NSExtensionFileProviderDownloadPipelineDepth` ships at 4 — inside the 1–128 legal range (`NSFileProviderReplicatedExtension.h` L339–341). It is a plist value and can be retuned without a code change. It is not waiting on a throughput benchmark: four in-flight `files.get?alt=media` calls cannot approach the 325,000 units/min/user ceiling on either published per-method price (5 for `files.get`, 200 for `files.download`).

**Acceptance 4** — in the sentence that compares the memory numbers to "the pipeline depth in Assumption 4", replace that comparison with "a plist constant, like clause 13".

Replace the whole of **Open question 3**.

---

## Q4 — QuickLook / Space-bar preview

**Decision.** Do not block. This feature does not change if Space-bar or column-view preview calls `fetchContents`. Already settled by SCR-0012 on 2026-08-15; this spec's Q4 is a leftover.

The question as written assigns the finding to SCR-0012. SCR-0012 answered the right question and bounced the load-profile fact here. The question that decides *this* architecture is: does a possible QuickLook-driven fetch storm require a different `fetchContents`? No.

**Reasoning.** `spec-SCR-0012.md` Decisions (2026-08-15) and `docs/reviews/review-SCR-0012.md` Job 2 already closed it as "not a blocker" and "a SCR-0006 load-profile fact". This spec already puts QuickLook, thumbnails, and `NSFileProviderExtensionNonMaterializingProcessNames` in Out of scope. Those are the levers.

What this feature already has is the load bound: depth 4 (clause 13), stream-to-disk (clause 4), a 10-second in-extension retry budget (clause 14), and a system `cancel` if progress stalls (`NSFileProviderReplicatedExtension.h` L405–411). A higher call rate uses that path more often. It does not invent a second one.

If a later device check shows QuickLook forcing materialization, the response is the already-out-of-scope UserDefaults list, not a rewrite of this feature. The header (`L361–367`):

> The extension can set an array of strings into the UserDefault key "NSFileProviderExtensionNonMaterializingProcessNames". A process whose executable's filename on disk is an exact match for an entry in this array will not be allowed to fetch items in the extension's domains.

That list is checked for POSIX accesses (macOS 11.0) and for file-coordination downloads (macOS 11.4). It is a name list, not a new download implementation.

**Cost if wrong.** Column-view or Space-bar downloads full blobs. Depth 4 still caps concurrency. The expensive mistake would be building a QuickLook extension or local renderer to avoid `fetchContents` — that is SCR-0012's out-of-scope item, and it would download content too.

**Spec edit.**

Out of scope, thumbnails/QuickLook bullet — replace:

> - Thumbnails and QuickLook — SCR-0012.

with:

> - Thumbnails and QuickLook — SCR-0012. SCR-0012 settled on 2026-08-15 that whether Space-bar or column-view preview calls `fetchContents` is a load-profile fact for this path, not a blocker and not a reason to implement a QuickLook extension here.

Replace the whole of **Open question 4**.

---

## Q5 — Terminal state for an unsatisfiable `requestedVersion`

**Decision.** Keep the clause-9 mismatch row as written: `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid` with both versions in `NSUnderlyingErrorKey`. Transient. That is the settlement, not a deferral until Apple populates the parameter.

The question as written is the wrong one. It treats the four non-retry outcomes as a closed menu and asks which misdescription to pick for a version Drive can never produce. The question that decides this feature is: does `fetchContents` need a terminal mapping for a version the system never asks for? No.

**Reasoning.** The non-partial method, shipping 26.5 header, verbatim:

> The requestedVersion parameter specifies which version should be returned. A nil value means that the latest known version should be returned. Except for the error case, the version of the returned item is assumed to be identical to what was requested.
>
> requestedVersion is currently always set to nil. (`NSFileProviderReplicatedExtension.h` L330–334)

The error taxonomy on **this** method (`L369–387`) names four outcomes that are not retried: `NSFileProviderErrorNoSuchItem` (system deletes the local copy), `NSFileReadNoPermissionError` (presented), `NSFileProviderErrorNotAuthenticated` and `NSFileProviderErrorServerUnreachable` (presented, then back off until signalled). Then:

> Any other error, including crashes of the extension process, will be considered to be transient and will cause the download to be retried. (`L386–387`)

`NSFileProviderErrorVersionNoLongerAvailable` exists (`NSFileProviderError.h` L129–136, code `-2009`, `FILEPROVIDER_API_AVAILABILITY_V4_1` = `macos(12.3)` per `NSFileProviderDefines.h` L29):

> Returned by the provider to indicate that the requested version for an item cannot be provided.
>
> When a provider returns that error, it means the version for this item is definitively unavailable. It is intended to be returned by fetchPartialContentsForItemWithIdentifier, when NSFileProviderFetchContentsOptionsStrictVersioning is set, to tell the system that a remote update happened to the item that outdated the requested version.

The partial protocol repeats that (`NSFileProviderReplicatedExtension.h` L1298–1300), and the option itself says (`L100–104`):

> Set by the system to inform the provider that any other content version than the requested one will be discarded. If the provider cannot supply this version, it should fail with NSFileProviderErrorVersionNoLongerAvailable.

On the non-partial method that error is not in the four named outcomes, so it is "any other error" and is retried. Returning it from `fetchContents` would not become terminal; it would be a worse-named member of the same class as today's `NSXPCConnectionReplyInvalid` row. The dedicated code belongs to the out-of-scope partial protocol under `StrictVersioning`.

Drive will not save this path either. Current download guide: an earlier blob is `revisions.get?alt=media`, and "You can only download blob file content revisions that are marked as 'Keep Forever'." This feature calls `files.get?alt=media` (current bytes) and does not call `revisions.get`. A historical `requestedVersion` is unsatisfiable from this path — and the system does not send one.

`noSuchItem` stays banned for this row: it makes the system delete the local copy (`L372–376`). Permission, `notAuthenticated`, and `serverUnreachable` all misdescribe the cause and stop the domain. Transient-with-names is the only mapping that is both legal on this method and safe.

The seam row remains so acceptance 9 can assert classification when a test invents a non-nil `requestedVersion`. On a device the branch is dead while L334 holds.

**Cost if wrong.** Apple starts passing a non-nil `requestedVersion` on the non-partial method for a version Drive can never produce. The system retries. Clause 14 still caps in-extension retry; a fetch that stops making progress is cancelled (`L405–411`). The user sees a pie that stops, not a deleted file. If a later spec implements `NSFileProviderPartialContentFetching`, that spec returns `NSFileProviderErrorVersionNoLongerAvailable` under `StrictVersioning` as the header requires — it does not change this table.

**Spec edit.**

**Clause 9**, version-mismatch row — replace the cell:

> `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid`, `NSUnderlyingErrorKey` describing both versions — transient, so the system re-requests once the store has caught up (see Open question 5 for the unbounded case)

with:

> `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid`, `NSUnderlyingErrorKey` describing both versions — transient, so the system re-requests once the store has caught up. The unbounded "Drive can never produce this version" case cannot fire on this method: `requestedVersion` is currently always nil (`NSFileProviderReplicatedExtension.h` L334). `NSFileProviderErrorVersionNoLongerAvailable` is the partial-protocol error under `StrictVersioning` and is not a terminal code on `fetchContents`.

**Clause 9**, the paragraph under the table that ends "a `requestedVersion` Drive can no longer produce would retry forever with nothing in the log naming why" — keep. The row's `NSUnderlyingErrorKey` is what names why. Do not add a fifth terminal.

**Risk 4** — replace the last sentence:

> Clause 9's version-mismatch row and acceptance 9 make the classification explicit and assertable at the clause-0 seam instead of leaving it to the catch-all; Open question 5 records what is unsettled.

with:

> Clause 9's version-mismatch row and acceptance 9 make the classification explicit and assertable at the clause-0 seam instead of leaving it to the catch-all. Settled 2026-08-15: the row stays transient; a terminal mapping is not available on this method and is not required while `requestedVersion` is always nil.

**Acceptance 9** — no change. It already asserts the clause-9 version-mismatch domain and code.

Replace the whole of **Open question 5**.

---

## Open questions section (whole)

Replace `## Open questions` through the end of item 5 with:

```
## Open questions — none remain open

Settled 2026-08-15 in `docs/reviews/decisions-SCR-0006.md`. Nothing below blocks planning
or implementation.

1. Partial / incremental content fetching — not implemented. The system falls back to
   `fetchContents`. A MIME or `Range` audit cannot change that.
2. `md5Checksum` verification — off. Length (clause 16) is the gate. Not waiting on telemetry.
3. Pipeline depth — 4, the shipped plist value. Not waiting on a throughput benchmark.
   SCR-0019 already builds on this number.
4. QuickLook / Space-bar — not a blocker. Settled by SCR-0012 the same day as a load-profile
   fact for this path.
5. Unsatisfiable `requestedVersion` — keep the clause-9 transient row. The non-partial
   method is always passed nil; `VersionNoLongerAvailable` belongs to the out-of-scope
   partial protocol.
```

Insert a short **Decisions** heading above that section if the spec wants the same shape as SCR-0012 / SCR-0007; the five paragraphs in this file are the record.
