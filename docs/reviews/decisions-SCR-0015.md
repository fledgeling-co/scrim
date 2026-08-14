# Decisions — SCR-0015 open questions

**Date:** 2026-08-15
**Spec:** `docs/specs/spec-SCR-0015.md`
**This file only.** Decisions and the spec text that records them. The spec itself is not edited here.

None of the six waits on a human, a later spec, or an experiment nobody has scheduled. Gate zero still runs — that measurement is this spike — but it is not a planning fork. SCR-0019 was allocated on 2026-08-15 as the shipping pin feature because this spike's clause 22 says its code is not promoted. Questions about what this spike ships are answered against that split.

Where a question was framed as a measurement that cannot change the architecture, the decision is do not block. Where it asked the wrong thing, the right question is answered instead.

**First-party sources (not `docs/deep-research/`):**

- Shipping SDK `MacOSX26.5.sdk` (`xcrun --sdk macosx --show-sdk-version` → `26.5`; `xcrun --sdk macosx --show-sdk-path` → `/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk`, realpath `MacOSX26.5.sdk`):
  - `FileProvider.framework/Headers/NSFileProviderItem.h`
  - `FileProvider.framework/Headers/NSFileProviderManager.h`
  - `FileProvider.framework/Headers/NSFileProviderReplicatedExtension.h`
  - `FileProvider.framework/Headers/NSFileProviderError.h`
- Google Drive, retrieved 2026-08-15:
  - [Usage limits](https://developers.google.com/workspace/drive/api/guides/limits) (updated 2026-07-31)
- Sibling specs dated 2026-08-15: `spec-SCR-0019.md` D1/R5/R14/R22/R27, `spec-SCR-0008.md` clause 17. `DESIGN.md` on Keep Offline and rate limiting.

After these land in the spec, nothing in SCR-0015's open-question list blocks planning.

---

## Already settled elsewhere on 2026-08-15 and not struck here

**The shipping architecture is SCR-0019's, not this spike's.** `spec-SCR-0019.md` D1, same day:

> Ship the policy for retention *and* our own durable fill, rather than either alone.

That spec already treats this spike's gate zero as unanswered and ships fill anyway, because the header documents automatic scheduling only for a move-in. R22 here already says neither arm is promoted. This pass does not reopen D1. It closes the six questions this spec still listed as if the architecture were waiting.

**Per-root progress is already a store count.** `spec-SCR-0008.md` clause 17: completion is "counted from the store's pin set — items done over items known, never a predicted total." `spec-SCR-0019.md` R27: "No progress figure is derived from `globalProgress(for:)`, which is domain-wide and additive and cannot be scoped to a root." Q2 below does not invent a third source.

---

## Q1 — Does marking an already-enumerated folder eager materialize its existing descendants?

**Decision.** For every purpose that would change an architecture, **no**. The header does not document materialization of an already-enumerated subtree when the root's policy changes. The only documented automatic trigger is a move-in. Treat Arm A as expected to fail gate zero. Gate zero still runs and is recorded verbatim (R6, R20) — that is what this spike is for — but a surprising yes does not promote Arm A (R22) and does not remove SCR-0019's fill.

The question as written is this spike's measurement, not a planning fork. SCR-0019 already chose the hybrid. Do not wait on the run to plan the shipping feature, and do not add a third arm.

**Reasoning.** `NSFileProviderItem.h` on `.downloadEagerlyAndKeepDownloaded`, read 2026-08-15 from `MacOSX26.5.sdk`:

> Download this item eagerly (i.e before it is read.)
> Keep downloading remote updates eagerly.
> Prevent eviction on low disk pressure and other triggers.
>
> When an item with the inherited policy is moved into a folder with
> this policy, the system will automatically schedule a download.

That is the entire automatic-schedule sentence. It names a move-in. It does not name a policy change on a folder whose children are already enumerated.

The same header on `.inherited`:

> Inherit the content policy of the parent folder.
>
> This is the default policy on every item other than the root.

Inheritance is the default we re-answer. It is not a recursive fill primitive. The manager is explicit that no such primitive exists. `NSFileProviderManager.h` on `requestDownloadForItemWithIdentifier:requestedRange:completionHandler:`:

> This method cannot be used to download directories recursively. When invoked on a
> dataless directory, it will trigger an enumeration of the directory, causing a
> materialization of the directory one level down only. All the children of the
> directory will remain dataless after the enumeration.

`NSFileProviderReplicatedExtension.h` sanctions both routes together, still per item:

> If the provider wishes to force materialization of a given item, the provider should use
> `-[NSFileProviderManager requestDownloadForItemWithIdentifier:requestedRange:completionHandler:]`,
> or configure the `-[NSFileProviderItem contentPolicy]`.

"Configure `contentPolicy`" is how retention is expressed. It is not a documented tree walk. SCR-0019 D1 already made the asymmetric bet: policy ships for eviction-prevention regardless; fill ships because the header is silent on already-enumerated trees. This spike's job is to write down what the system actually does (R20), not to choose what ships.

**Cost if wrong.** If gate zero comes back positive and the system fills the tree, SCR-0019's fill queue is redundant work. That spec already accepted the cost: reconciliation reads the system's materialized set, so an already-materialized item is never requested. Betting the other way — skipping fill until this run lands — is what left seven specs reading a pin set nobody writes. The costs are not symmetric.

**Spec edit.**

Context, the sentence that begins "What no source documents is how aggressively" — replace with:

> The header documents automatic scheduling only when an `.inherited` item is *moved into* an eager folder. It does not document materialization of an already-enumerated subtree whose root's policy changed. For planning, that silence is treated as no (see Decisions). Gate zero (R6) still runs and is recorded verbatim (R20), because a surprising yes is the most consequential measurement available. It is not a shipping fork: R22 and SCR-0019 D1 already chose policy-for-retention plus our own fill.

**R22** — replace with:

> 22. Neither arm's code is promoted into the shipping feature by this spike. The shipping pin set is SCR-0019. The winner here is a recorded observation that may refine SCR-0019's A4/A5 bounds; it does not replace that spec.

**Out of scope, first bullet** — replace with:

> - Shipping "Keep Offline" as a user-facing action, Finder custom action, or settings row — that is SCR-0019, allocated 2026-08-15 because this spike's clause 22 says its code is not promoted.

Replace the whole of **Open question 1**.

---

## Q2 — Does the declarative route expose enough progress for SCR-0008's per-root readout?

**Decision.** **No.** The declarative route has no per-root completion signal. `globalProgress(for:)` is domain-wide and additive. Per-root completion is counted from SCR-0019's pin-set store and rendered by SCR-0008 clause 17. R14 still records what each arm can observe — that is instrumentation, not a winner-splitting criterion.

The question as written treats progress granularity as a reason this spike might pick Arm A and then fail the menu bar. That is the wrong fork. This spike does not ship the menu bar, and Arm A cannot be the source of a per-root fraction even if gate zero is positive.

**Reasoning.** `NSFileProviderManager.h` on `globalProgressForKind:`, read from the same 26.5 header:

> This progress tracks all the ongoing kind of operations (from disk to the provider).
> …
> The global progress exposes the two following data:
> - Number of items with an ongoing matching kind operation along with the grand total;
> - Number of bytes already transferred along with the total amount of bytes to transfer.
>
> `totalUnitCount` will only be reset when there are no operations left. If new operations of the matching
> kind arrive while the global progress is already ongoing, they will just be summed to the existing global
> progress.
>
> By default, when no matching kind operations are active, the progress has its values set to 1 and its state set
> to finished.

No container identifier. No per-root scope. New work is summed into one domain-wide progress. Idle is `1` and `finished`, not zero — the same header fact SCR-0008 already recorded.

`contentPolicy` is a readonly property we answer (`NSFileProviderItem.h`: "Declarative API to define the item content policy"; `@property (nonatomic, readonly) NSFileProviderContentPolicy contentPolicy`, after the protocol's `@optional` marker at L327). Setting a root eager does not install a progress publisher on that root.

SCR-0008 clause 17 already chose the only source that can name a root: "a completion figure **counted from the store's pin set** — items done over items known." SCR-0019 R27 forbids deriving that figure from `globalProgress`. R14's job is to write down whether `isDownloading` / `isDownloaded` transitions and a retained `globalProgress` move at all, so the decision document can say honestly what Arm A can and cannot feed. Missing per-root granularity is the expected finding, not a split.

**Cost if wrong.** If a later macOS adds a per-container progress API, SCR-0008 can read it then. Building this spike's winner around a signal the 26.5 header does not have would leave the menu bar drawing `—` or a domain-wide blob. The expensive mistake is treating Arm A's terminal state as "Complete" for a root whose descendants are still dataless.

**Spec edit.**

**R14** — replace the last clause ("the inputs `menubar-pinned-roots.html` and SCR-0008 need") with:

> the inputs `menubar-pinned-roots.html` and SCR-0008 need. A missing per-root signal does not split the winner and does not block SCR-0008: that surface counts from the store (SCR-0008 clause 17; SCR-0019 R27). R14 is a recording requirement.

Context, the sentence that ends "which is the brief's second open question" — replace with:

> The spike does not build either surface. Per-root completion is SCR-0019's store counters, rendered by SCR-0008 clause 17. R14 records whether each arm can observe *any* progress signal; it is not a decision fork.

**R21** is unchanged: an arm that cannot supply pre-flight, progress, or durable resume is still named as such in the decision document, scored on more than speed.

Replace the whole of **Open question 2**.

---

## Q3 — Does Arm A respect Drive's per-user ceiling, or does it burst into 403/429?

**Decision.** Do not block. 403/429 is a recorded metric (R11), not a pass/fail and not a reason to pick an arm. Both arms that actually materialize the tree spend ≥ *B* × 200 download units against the same 325,000 units/min per-user ceiling. Rate limiting is normal operation. Do not add a "respects the ceiling" criterion. Do not add a throttle variant for Arm A — there is no public knob on the system's scheduler.

The question as written asks us to predict system behaviour the header does not document. The question that decides this spike is: does a burst change what this spike builds or what SCR-0019 ships? No.

**Reasoning.** Google's current usage-limits page (updated 2026-07-31, read 2026-08-15):

> Per minute per user per project | 325,000 quota units

> If you exceed a quota, you'll receive a `403: User rate limit exceeded` HTTP status code response. Additional rate limit checks on the Drive backend might also generate a `429: Rate limit exceeded` response. If this happens, you should use an exponential backoff algorithm and try again later.

Per-method, same page:

> Read items, such as `files.get` | 5
> List items, such as `files.list` | 100
> Download items, such as `files.download` | 200
> Edit items, such as `files.update` | 50

So *B* = 10,000 blobs is ≥ 2,000,000 download units, ≥ ~6.2 minutes at the per-user ceiling before transfer time — the floor AC6 already uses. Both arms hit that floor if they are valid. The system's eager scheduler has no documented per-user cap and no Info.plist depth we can set; Arm B's A4 caps are ours. Whichever bursts more is a number R11 already captures.

`DESIGN.md`: "Three of the four failure classes are not faults. Rate limiting, automatic eviction and offline are normal operation." SCR-0019 R22 already handles `403 userRateLimitExceeded` and `429` as a non-fault class on the shipping fill path. A spike that treated fewer 403s as a win would score an arm that did less work.

**Cost if wrong.** Arm A saturates the ceiling and the run is a long 403 series. That is a recorded finding in the decision document (R19, R21), not a failed spike, and it is evidence *for* SCR-0019's bounded fill rather than against running this measurement. An arm that never 403s because it never downloaded is already rejected by AC6.

**Spec edit.**

**R11** — after "every HTTP 403 and 429 with its Drive reason string" add:

> A 403 or 429 is a data point, not a run failure (`DESIGN.md`: rate limiting is normal operation). Neither arm is scored as correct for hitting fewer of them if it is also slower or incomplete.

Replace the whole of **Open question 3**.

---

## Q4 — Does a root policy survive a `changes.list` refresh? Is `.inherited` sticky?

**Decision.** The question is the wrong one. `contentPolicy` is not a setter and `.inherited` is not a stored sticky bit. It is the default we re-answer on every item we return. A `changes.list` update that re-reports descendants does not require a policy rewrite. No re-assertion pass. No stickiness experiment.

The right question: do we need a second write on descendants after a metadata refresh? No.

**Reasoning.** There is no API that "sets" a policy on an item. `NSFileProviderItem.h`:

> Declarative API to define the item content policy according to the available NSFileProviderContentPolicy
>
> `@property (nonatomic, readonly) NSFileProviderContentPolicy contentPolicy`

The property sits after `@optional` (L327). A pin is what our item objects *answer*. `.inherited` is "the default policy on every item other than the root", so descendants need no write at all — the same rule SCR-0019 R5 already ships.

A Drive `changes.list` delta causes us to re-vend items on the working set. We answer the same function every time: pin root → `.downloadEagerlyAndKeepDownloaded`; everything else → `.inherited`. The refresh cannot clear a stored policy because none is stored. The pin set in our SQLite (R7) is what makes the root keep answering eager after a kill, a relaunch, or a metadata rewrite.

Re-asserting `.inherited` on every descendant after a delta would be a no-op that looks like work, and on a 10,000-item tree it would be a working-set flood for no header reason.

**Cost if wrong.** If a later macOS cached a previous policy and ignored a later `.inherited` answer, descendants could stay eager after an unpin, or stay lazy after a pin. SCR-0019 already signals the working set after a pin or unpin so the system re-reads what we answer; R7 here already forbids learning the pin from the filesystem. A stickiness bug would show up as SCR-0016 failing to evict after unpin, which that spec already owns. It would not change this spike's two arms.

**Spec edit.**

**R7** — append:

> Both arms answer `contentPolicy` from that store on every item they return: a pin root → `.downloadEagerlyAndKeepDownloaded`; every other item → `.inherited`. A `changes.list` refresh that re-reports a descendant is not a reason to rewrite policy. Descendants stay `.inherited` by not writing them.

Replace the whole of **Open question 4**.

---

## Q5 — Does automatic eviction evict an eagerly-pinned item, and is that a duplicate transfer?

**Decision.** **No.** An item answering `.downloadEagerlyAndKeepDownloaded` — or inheriting that policy from such a parent — is not evicted under disk pressure. That is what the policy is for. This spike does not induce disk pressure. R12's duplicate-transfer definition stays kill-scoped and is not extended to automatic eviction.

The question as written conflates two policies. The corpus sentence about the system evicting "automatically and without involving your file provider extension" is the `.downloadLazily` behaviour. The eager policy is the exception.

**Reasoning.** Same 26.5 header, two adjacent cases:

`.downloadLazily`:

> Allow eviction on low disk pressure and other triggers.
>
> This is the default policy on the root on macOS.

`.downloadEagerlyAndKeepDownloaded`:

> Prevent eviction on low disk pressure and other triggers.

`NSFileProviderManager.h` on `evictItemWithIdentifier:`: a directory evict stops at a non-evictable child and returns `NSFileProviderErrorNonEvictableChildren`. `NSFileProviderError.h` on `NSFileProviderErrorNonEvictable` (L122–127):

> Returned by NSFileProviderManager if item eviction is failing because the item has not been assigned the evictable capability.

The eager policy is how a replicated extension marks an item non-purgeable (`AllowsEvicting` is deprecated in favour of `NSFileProviderContentPolicy` as of macOS 13). An inherited descendant of an eager root inherits "prevent eviction." There is nothing here for a disk-pressure variant to measure that the header has not already stated.

R12 defines a duplicate as a byte transfer for a `fileId` + content version already recorded terminal *before the kill*. That is a resume-correctness metric. A disk-pressure re-download of a still-pinned item, if a later macOS contradicted the header, would be a re-drive, not a kill-duplicate. SCR-0019 R14 already owns that path: an item the system reports evicted while the pin is in force returns to `pendingDownload`, with no error and no user-facing alarm.

**Cost if wrong.** If macOS 26.5 evicts eager items anyway under some undocumented "urgent" path, this spike will not have seen it. SCR-0019's reconciliation re-requests silently; the user loses bytes temporarily and gets them back. Inducing urgent disk pressure on a ≥10,000-item tree is not a controlled experiment this spike can run honestly, and it cannot change either arm's shape.

**Spec edit.**

**R12** — after the duplicate-transfer definition, add:

> The definition is kill-scoped. Automatic eviction under disk pressure is not part of this count. An eagerly-pinned item is not evicted under disk pressure (`NSFileProviderItem.h`: the eager policy prevents eviction on low disk pressure and other triggers).

**Out of scope** — add a bullet:

> - Disk-pressure / automatic-eviction behaviour of an eager pin. The header says the eager policy prevents it. A surprising eviction while a pin is in force is SCR-0019 R14's re-drive, not a variant of this spike.

Replace the whole of **Open question 5**.

---

## Q6 — Is Arm A's materialization just the working set, because a Finder window is open?

**Decision.** Do not add a Finder-open variant. Do not block. A3's closed-window control *is* the experiment. A Finder-open run cannot distinguish policy from access, so it cannot change the architecture.

The question as written asks for a second corpus of runs nobody has scheduled. The right question is: does this spike need a Finder-open arm to trust gate zero? No.

**Reasoning.** `NSFileProviderReplicatedExtension.h` on `fetchContents`:

> When the user accesses the item, the system makes a request for the contents of
> the item.

And on materialized directories:

> Traversals of dataless directories by applications trigger an enumeration
> against the file provider extension; traversals of materialized directories
> do not.

Opening Finder on the pinned root is user access. It enumerates dataless directories and, for anything the user or a preview touches, calls `fetchContents`. A positive materialization count with the window open would not be evidence that *policy* filled the tree. It would be evidence that Finder did.

A3 already closes the Finder window, keeps the host awake, and runs on AC power, for that reason. If materialized descendants stay at zero for the observation window with the window closed, Arm A failed gate zero — the expected outcome under Q1 — and R6 forces the remaining measurements onto Arm B. If they rise with the window closed, the policy (or some other non-Finder trigger) did the work, and that is the R20 finding. Either way the shipping feature is SCR-0019's fill.

Six completion runs on a ≥10,000-item tree is already hours, with a ≥6.2-minute quota floor per run. A Finder-open pair would double the wall-clock to answer a question the access-path header already answers.

**Cost if wrong.** We miss that the system only fills when Finder is looking. That would mean Arm A is not a policy-driven fill — it is working-set driven — which is a gate-zero failure by another name, already forced to Arm B and already the SCR-0019 bet. Opening the window to "save" Arm A would confound the only measurement this spike exists to record.

**Spec edit.**

**A3** — replace with:

> 3. Arm A's gate-zero observation window is 30 minutes with the host awake, on AC power, and the Finder window for the pinned root closed. Tunable run parameter. There is no Finder-open variant: opening the window is user access (`fetchContents` / dataless-directory enumeration) and cannot be told apart from a policy-driven fill.

**Out of scope** — add a bullet:

> - A Finder-open variant of gate zero. A3 closes the window so access-driven materialization cannot be mistaken for policy.

Replace the whole of **Open question 6**.

---

## Replacement for the spec’s Open questions section

```
## Decisions (formerly open questions)

Settled 2026-08-15 in `docs/reviews/decisions-SCR-0015.md`. Nothing below
blocks planning. This spike still runs its measurements. It does not
choose what ships — that is SCR-0019. Where a decision and earlier
wording disagree, the decision wins.

- **Q1 — already-enumerated eager fill.** No, for planning. The header
  documents automatic download only on move-in of an `.inherited` item,
  not on a policy change of an existing subtree. Gate zero (R6) still
  runs and is recorded (R20). A surprising yes does not promote Arm A
  (R22) and does not remove SCR-0019's fill.
- **Q2 — Arm A progress vs SCR-0008.** No per-root signal. `globalProgress`
  is domain-wide. Per-root completion is SCR-0019's store counters,
  rendered by SCR-0008 clause 17. R14 records; it does not split the
  winner.
- **Q3 — Arm A vs the 325,000 units/min ceiling.** Do not block. 403/429
  is a recorded metric (R11), not a pass/fail. Both valid arms spend
  ≥ *B* × 200 download units against the same ceiling. Rate limiting is
  normal operation.
- **Q4 — `.inherited` across a `changes.list` refresh.** Wrong question.
  `contentPolicy` is a readonly answer, not a setter. `.inherited` is the
  default we re-answer. No re-assertion pass (R7).
- **Q5 — disk-pressure eviction of an eager pin.** No. The eager policy
  prevents eviction on low disk pressure and other triggers. R12 stays
  kill-scoped. A surprising eviction is SCR-0019 R14's re-drive.
- **Q6 — Finder window as a confounder.** No variant run. A3 closes the
  window. Opening Finder is user access and cannot be told apart from
  policy.
```

## Status line replacement

```
**Status:** Triaged — ready to plan (Q1–Q6 settled in `docs/reviews/decisions-SCR-0015.md`)
```
