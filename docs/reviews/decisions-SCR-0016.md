# Decisions — SCR-0016

**Date:** 2026-08-15
**Kind:** decision pass, not a review. The adversarial findings for this spec
were already applied (`docs/reviews/review-SCR-0016.md`; spec banner).
**Scope:** every Open question in `docs/specs/spec-SCR-0016.md`. Each one is
decided here. Nothing is deferred to a human or to an experiment that has
not been scheduled.
**Sources used:** the shipping **macOS 26.5 SDK** headers
(`xcrun --sdk macosx --show-sdk-version` → `26.5`;
`xcrun --sdk macosx --show-sdk-path` →
`/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk`);
Apple's current File Provider pages (quoted below); the other
`docs/specs/spec-SCR-00*.md` that already settled overlapping questions on
2026-08-15.
**Sources not used:** `docs/deep-research/` (explicitly excluded — that
corpus has contradicted these headers in this repo). None of the five
questions turns on a Google Drive API fact, so Google's documentation was
not consulted.

---

## Already settled elsewhere and not struck here

Three of the five "open" questions were already answered on 2026-08-15 in
other specs, or already answered by this spec's own clauses, and then left
sitting in the Open questions list.

- **Q1** is already decided by this spec's own clauses 15–17 (the control
  exists; Scrim enforces; default is off) and is treated as settled by
  **SCR-0019 D6**, which cites "SCR-0016 Q1 already establishes" that the
  Settings surface owns mock-copy on `settings-offline.html`.
- **Q4** (plist / Finder pre-flight on a custom action) is already decided
  by **SCR-0010 clause 24**, settled 2026-08-15: "There is no plist
  pre-flight for a custom action." Free Up Space is `app.scrim.action.freeUpSpace`
  (SCR-0010 clause 12), a fire-and-forget custom action. **SCR-0019
  clause 30** already exposes `clearPin(root:)` to this spec's clause 11
  and waits for `waitForStabilization` before `evictItem`.
- **Q5** (a 10-item selection cap) is already how **SCR-0010** is specified:
  clause 18 is `@count > 0` over the whole selection, and AC15 drives a
  synthetic 3,000-item selection. Apple's custom-action contract names no
  cap.

Q2's *signal* is also already consumed as a fact by SCR-0005 clause 21 and
SCR-0019 clause 13 (`materializedItemsDidChange` plus
`enumeratorForMaterializedItems`). SCR-0018 Q4 is the same question as
this spec's Q2 and is still listed as open there; the decision below is
the one both specs should record.

---

## Q1 — cache-ceiling hint copy

**Decision.** Do not block planning on the hint. Clauses 15–17 stand. The
hint on `settings-offline.html` is a lie if it implies the OS enforces the
cap, and the rewrite belongs to the Settings surface's own spec when that
spec is written — not here.

**Reasoning.** The question as written already answers itself: "Copy only;
the control's existence is settled by clauses 15–17." The mock currently
reads "macOS removes the least recently used first"
(`design/mocks/html/settings-offline.html`). The 26.5 header for
`.downloadLazily` says the system will "Allow eviction on low disk pressure
and other triggers" (`NSFileProviderItem.h`,
`NSFileProviderContentPolicyDownloadLazily`). There is no content-policy
value, manager API, or domain property that accepts a byte ceiling. A
measurement of Finder copy cannot change the enforcement architecture
this spec already owns. SCR-0019 D6 already treats this Q as the
precedent for Settings owning mock-copy on that screen.

Recommended hint for the Settings spec, matching clauses 15–17: "Applies
to files opened once and kept around, not to the folders above. When a
limit is set, Scrim removes the least recently used cached files first.
macOS may still free space when this Mac is low on disk."

**Cost if wrong.** Users read the current hint and think a set ceiling is
an OS guarantee. Support load, not a code-path failure. Replacing one
sentence in Settings is the recovery. Shipping no ceiling (or shipping it
on by default) would be the architectural miss, and clauses 15 and R4
already refuse that.

**Spec edit.** Replace the Q1 bullet. No change to clauses 15–17.

> **Q1 — Settled 2026-08-15.** Copy only; clauses 15–17 stand. The
> `settings-offline.html` hint that "macOS removes the least recently used
> first" is rewritten by the Settings surface's own spec to name Scrim as
> the enforcer and macOS as the urgent-disk backstop. This spec does not
> own that string.

---

## Q2 — signal for automatic eviction

**Decision.** The question is framed wrongly as "system signal *or* polled
delta." The system posts a signal; this feature then enumerates the
materialized-set delta from its last saved anchor and attributes by
exclusion. Do not poll as the primary path. Do not wait for a measurement
to discover a callback the header already names.

Primary wake: `materializedItemsDidChangeWithCompletionHandler:` and
`NSFileProviderMaterializedSetDidChange`. On either wake, set a flag and
run one coalesced enumeration as a timed task (2 s coalesce), from the
last saved materialized-set sync anchor, via
`enumeratorForMaterializedItems()`. Fallback: the same enumeration every
30 s if no wake produced one — SCR-0001 R18 requires a polling fallback,
and 30 s is the interval SCR-0008 already uses for status derivation.
Attribution window: previous materialized-set anchor → this enumeration.
A disappeared identifier is system-eviction only after it is absent from
(a) any `EvictionRun` this feature completed in that window (clauses
2–10, 16), (b) remote delete / trash / move identifiers SCR-0005's delta
loop applied in that window, (c) local-delete identifiers SCR-0007
applied in that window. Residual goes to SCR-0018, which presents it
(its clause 13). Unattributable shrinks stay in diagnostics (clause 20)
and are not presented.

**Reasoning.** Quoted from the 26.5 SDK, `NSFileProviderManager.h`:

> Posted when the materialized set has changed.
> Interested clients can then use the materialized set enumerator
> returned by -enumeratorForMaterializedItems to enumerate changes on
> the materialized set.
> Note, this notification starts to be posted only after
> `+[NSFileProviderManager getDomainsWithCompletionHandler:]` is called.
>
> `FOUNDATION_EXPORT NSNotificationName const NSFileProviderMaterializedSetDidChange`

And from `NSFileProviderReplicatedExtension.h`, on
`materializedItemsDidChangeWithCompletionHandler:`:

> This method is called when a new directory is materialized or when a
> materialized directory is rendered dataless.
>
> Since this method is called on every change of the set of materialized
> items, it is advisable to use it to set a flag and perform any
> resulting work as a timed task rather than performing any work
> directly.
>
> This call is not expected to take more than a few seconds to complete.

Apple's current *Synchronizing the File Provider Extension* page (retrieved
2026-08-15) says the same in one sentence:

> The system calls your file provider's materializedItemsDidChange(completionHandler:)
> method and posts a NSFileProviderMaterializedSetDidChange notification
> when it materializes a new item or when it renders a materialized item
> dataless. Your file provider must then enumerate the changes by calling
> enumeratorForMaterializedItems() … and use the provided enumerator to
> access the changes since the previous sync anchor.

SCR-0005 clause 21 already enumerates that set from its own saved anchor
on `materializedItemsDidChange`. SCR-0019 clause 13 already reconciles
pin membership the same way. This feature does not invent a third
observation path; it consumes the same wake, subtracts the identifier
sets those two specs already write (plus its own `EvictionRun`), and
hands the residual to SCR-0018. SCR-0018's out-of-scope section already
assigned that split on 2026-08-15 ("SCR-0016 owns detection and
attribution of the shrink (its Q2) and this spec owns the cause and its
presentation") and then left its own Q4 open. Close both.

The 30 s fallback is not a second architecture. SCR-0001 R18: "a missed
notification is expected — consumers must be correct under a polling
fallback, and no correctness decision may be made on a notification
alone." The header's "timed task" is the coalesce; the 30 s tick is the
missed-wake guard, matching SCR-0008.

**Cost if wrong.** If the system evicts this domain without posting
either wake, the explanation is up to 30 s late — still better than a
false explanation on a remote delete, which is the failure clause 14 and
SCR-0018 clause 5 already name. If the fallback never fires because the
extension is not running, the user sees dataless files that download on
open and no explanation; DESIGN.md treats automatic eviction as normal
operation, so a missed explanation is cheaper than a wrong one. If
SCR-0005 or SCR-0007 fail to record applied removals, residual attribution
widens and ordinary remote deletes present as "macOS freed space"; that
is why exclusion is load-bearing and why unattributable shrinks are
diagnostics-only.

**Spec edit.** Replace clause 14 in full. Close Q2. Leave AC12 as written
(it already tests attribution against a synthesized shrink).

> 14. Detection of automatic eviction is event-driven. The extension
>     observes `materializedItemsDidChangeWithCompletionHandler:` and
>     `NSFileProviderMaterializedSetDidChange`, coalesces those wakes into
>     one materialized-set enumeration from the last saved sync anchor
>     (a timed task, 2 s coalesce — not work on the callback itself), and
>     falls back to that same enumeration every 30 seconds if no wake
>     produced one. The attribution window is the interval between that
>     previous anchor and this enumeration. A shrink in that window is
>     attributed to system eviction only after excluding every identifier
>     recorded as (a) an item this feature's own run evicted (clauses
>     2–10, 16), (b) a remote delete, trash or move applied by SCR-0005's
>     delta loop, or (c) a local user delete through SCR-0007. What
>     remains is handed to SCR-0018, which presents the automatic-eviction
>     explanation (its clause 13): bytes freed, that macOS did it because
>     the Mac was low on space, that the files are still in Drive and
>     download again on open, and that kept-offline folders were not
>     touched. A shrink that cannot be excluded and cannot be attributed
>     shall be recorded in diagnostics (clause 20) and not presented. It
>     is normal operation: not an error; this path shall emit no
>     error-classification record of its own and no decoration change
>     (SCR-0009).

> **Q2 — Settled 2026-08-15.** Event-driven enumeration of the
> materialized set, then exclusion; not a poll-as-primary, and not "no
> known signal." See clause 14. Closes the same question as SCR-0018 Q4.

---

## Q3 — `evictItem` on a directory with unsynced descendants

**Decision.** The question as written is the wrapping question, and the
header answers it: a directory fails with `nonEvictableChildren`; the
descendants' reasons arrive in `underlyingErrors`. Clause 4's unwrap
stands.

The question AC10 actually needs is different: which *child* code a
modified descendant produces. Do not pick one. The 26.5 header names
`NSFileProviderErrorUnsyncedEdits` as the child code for unsynced
content. Apple's current `evictItem` page, retrieved 2026-08-15, also
says a *document* with local changes fails with
`NSFileWriteNoPermissionError`. Clause 5 already maps both. AC10 asserts
that whichever of those two the system raised, the mapping held — not
that Q3 would have chosen between them.

If `nonEvictableChildren` arrives with an empty `underlyingErrors`
array, record one `unknown` blocker on the directory itself rather than
dropping the failure.

**Reasoning.** Quoted from the 26.5 SDK, `NSFileProviderManager.h`
(`NSFileProviderManager (Eviction)`):

> When called on a directory, first each of the directory's children
> will be evicted (child files are made dataless, child directories are
> recursively evicted). Then the directory itself will be made dataless.
> If a non-evictable child is encountered, eviction will stop immediately
> and the completionHandler will be called with the
> NSFileProviderErrorNonEvictableChildren error. The error will include
> information on why and which children could not be evicted in
> -[NSError underlyingErrors].
>
> The materialization state of the remaining items may be either
> materialized or evicted, depending on the traversal order.
>
> Eviction might fail with the following errors :
>   - NSFileProviderErrorDomain.NSFileProviderErrorUnsyncedEdits if the
>     item had non-uploaded changes.
>   - NSFileProviderErrorDomain.NSFileProviderErrorNonEvictable if the
>     item has been marked as non-purgeable by the provider.
>   - NSPOSIXErrorDomain.EBUSY : if the item has open file descriptors
>     on it.
>   - NSPOSIXErrorDomain.EMLINK : if the item has several hardlinks.
>   - other NSPOSIXErrorDomain error codes if the system was unable to
>     access or manipulate the corresponding file.

And from `NSFileProviderError.h`, `NSFileProviderErrorNonEvictableChildren`
(= `-2006`):

> Returned by NSFileProviderManager if directory eviction failed because
> the target contains non-evictable items.
>
> -[NSError underlyingErrors] is set to an array of the underlying
> errors. Each one has NSURLErrorKey set to identify the particular file
> or directory affected by this error. The number of reported failing
> items is capped to an implementation-defined number.
>
> + domain: NSFileProviderErrorDomain errorCode:
>   NSFileProviderErrorUnsyncedEdits error: if the item had unsynced
>   content.
> + domain: NSFileProviderErrorDomain errorCode:
>   NSFileProviderErrorNonEvictable error: if the item has been marked
>   as non-purgeable by the provider.
> + domain: NSPOSIXErrorDomain errorCode: EBUSY - if the item had open
>   file descriptors on it.
> + domain: NSPOSIXErrorDomain errorCode: EMLINK : if the item had
>   several hardlinks.

`underlyingErrors` is a real Foundation property, not a corpus invention.
`NSError.h`:

> Return a list of underlying errors, if any. It includes the values of
> both NSUnderlyingErrorKey and NSMultipleUnderlyingErrorsKey. If there
> are no underlying errors, returns an empty array.
>
> `@property (readonly, copy) NSArray<NSError *> *underlyingErrors`
> `API_AVAILABLE(macos(11.3), …)`

Apple's current `evictItem(identifier:completionHandler:)` page
(retrieved 2026-08-15) agrees on the directory wrap, and adds the
document-with-local-changes line that the header's "might fail with"
list does not carry:

> If the item is a document without local changes, this method deletes
> the local copy of the item's content. If the item has local changes,
> it fails with an NSFileWriteNoPermissionError error.
>
> If the system encounters a nonevictable child, eviction stops
> immediately, and the system calls the completion handler with a
> NSFileProviderError.Code.nonEvictableChildren error. The error
> includes information about the nonevictable child in its
> underlyingErrors property.
>
> Eviction might fail with the following errors:
> - NSFileProviderError.Code.unsyncedEdits if the item had nonuploaded
>   changes.
> - NSFileProviderError.Code.nonEvictable if the user has marked the
>   item as nonevictable.
> - EBUSY … EMLINK … other NSPOSIXErrorDomain …

`NSFileWriteNoPermissionError` is `513` in `FoundationErrors.h` ("Write
error (permission problem)"). It is not an `NSFileProviderErrorCode`.
Clause 5's separate `localChanges` row is therefore the right mapping
for that code if and when it appears; it is not a reason to collapse
`unsyncedEdits` into it, and it is not a reason to skip the
`nonEvictableChildren` unwrap.

A call whose *target* is the unsynced file itself (not a parent) fails
with `unsyncedEdits` or `NSFileWriteNoPermissionError` directly. That is
not Q3.

**Cost if wrong.** If a future OS returns `unsyncedEdits` on the
directory with no `underlyingErrors`, the new empty-array fallback
records one `unknown` (or, if the planner prefers, `notUploaded`)
blocker on the parent. The re-drive loop still walks siblings. Worse
UX — one folder-level row instead of named descendants — not a false
boolean. If `underlyingErrors` is capped (the header says it is),
later passes of clause 7 see the remaining offenders as they become
the new first blocker. If we had skipped the unwrap and treated the
parent as a single `notUploaded`, named-descendant AC1 would be
unsatisfiable on the path the header documents.

**Spec edit.** Append to clause 4. Close Q3. Amend the last sentence of
AC10.

Clause 4, append:

> If a `nonEvictableChildren` error carries an empty `underlyingErrors`
> array, record one blocker for the directory itself with reason
> `unknown` and the raw domain and code (clause 6), rather than dropping
> the failure or inventing descendant names.

AC10, replace the clause that reads "since Q3 is open on which one a
modified descendant produces" with:

> Q3 is settled as wrapping (`nonEvictableChildren` on the directory,
> child codes in `underlyingErrors`). The modified file's blocker reason
> is whichever of `notUploaded` / `localChanges` clause 5 maps the error
> the system actually raised to (`unsyncedEdits` /
> `NSFileWriteNoPermissionError`); the assertion is that the mapping
> held.

> **Q3 — Settled 2026-08-15.** Directory → `nonEvictableChildren`;
> unwrap `underlyingErrors`. A modified descendant is not "one or the
> other of the parent codes"; it is a child error, mapped by clause 5.

---

## Q4 — Finder pre-flight on eviction, and Free Up Space on a pinned tree

**Decision.** Two questions were glued together. Answer both.

1. Finder `NSFileProviderUserInteractions` alerts do not fire on
   eviction. That action set is closed and does not include Evict,
   Remove Download, or any custom-action identifier.
2. Free Up Space does not grow a pre-flight. Clause 11's pin-clear
   stands. The menu item is the confirmation; the result surface states
   the folder is no longer kept offline. Do not move this action onto
   FileProviderUI. Do not "measure alongside SCR-0015" — SCR-0015 ships
   nothing, SCR-0019 already owns `clearPin`, and a measurement cannot
   add a UserInteraction value the header does not list.

This is the same settlement SCR-0010 made on 2026-08-15 for Keep
Offline's *plist* alert, applied to the action this spec actually owns.

**Reasoning.** `NSFileProviderItem.h` lists the UserInteraction `action`
values in full:

> 'Move' … 'MoveOut' … 'MoveIn' … 'Copy' … 'CopyOut' … 'CopyIn' …
> 'Trash' … 'Create' … 'Delete' … 'ExcludeFromSync' … 'Rename'

There is no Evict. SCR-0010 clause 24 already recorded that closed set
on 2026-08-15 and concluded "Keep Offline is a custom action and is not
among them." Free Up Space is the same kind of action
(`app.scrim.action.freeUpSpace`, SCR-0010 clause 12).

Apple's current *Adding Actions to the Context Menu* (retrieved
2026-08-15) gives custom actions three plist keys — identifier, name,
activation rule — and then splits the two lanes:

> In macOS 11 and later, you can define custom actions directly in the
> File Provider extension. The system also adds these actions to the
> context menu; however, when the user selects them, your extension
> performs the action without presenting any additional UI elements.

That is clause 9. Putting a confirm sheet under Free Up Space would
require declaring it in the FileProviderUI extension, which would style
it as Keep Offline's sibling — the pairing `DESIGN.md` forbids — and
would contradict "eviction is instant" (SCR-0010 evidence). SCR-0019
clause 30 already sequences `clearPin` → `waitForStabilization` →
`evictItem` so clause 11 is not a racy side effect; it is an ordered
unpin then evict. R2's "destructive to a user commitment" is true and
is accepted: the user chose the item that says it frees space.

**Cost if wrong.** A user who right-clicks a 40 GB pinned folder and
hits Free Up Space loses the pin and the local bytes. That is what the
item says it will do. If that later proves accidental, add a
FileProviderUI confirm then — a one-action move, not an engine change.
If we ship a confirm now, we pay the sibling-styling defect and the
clause 9 rewrite for a fear the menu label already names. If a future
SDK adds Evict to UserInteractions, we can attach an alert as an
optimisation; we do not need one to be correct.

**Spec edit.** Close Q4. Amend R2. No change to clauses 9 or 11.

R2, replace the last sentence ("Q4 should settle whether it needs a
pre-flight alert before this ships.") with:

> Settled 2026-08-15: no pre-flight. UserInteractions cannot name this
> action; a custom-action confirm would move it onto FileProviderUI and
> pair it with Keep Offline. The result surface states the folder is no
> longer kept offline.

> **Q4 — Settled 2026-08-15.** No UserInteraction fires on eviction. No
> pre-flight on Free Up Space. Clause 11 stands. The SCR-0015
> measurement the question named is not a dependency.

---

## Q5 — selection-count cap on custom actions

**Decision.** There is no selection-count cap on custom actions in the
shipping SDK or in Apple's current action documentation. Do not invent a
10-item cap. Accept the identifier array Finder sends. The only bound
this feature owns is clause 7's examination cap (50,000 items / 8
passes). Multi-select Free Up Space is already how SCR-0010 is
specified.

A Finder-side truncation, if one is ever observed, does not change the
engine: the run reports what it was given.

**Reasoning.** `NSFileProviderCustomAction` in the 26.5 header:

> Perform a custom action identified by `actionIdentifier`, on items
> identified by `itemIdentifiers`.
>
> `- (NSProgress *)performActionWithIdentifier:…`
> `onItemsWithIdentifiers:(NSArray <NSFileProviderItemIdentifier> *)itemIdentifiers`

No maximum is documented on that array. Apple's current
`performAction(identifier:onItemsWithIdentifiers:completionHandler:)`
page (retrieved 2026-08-15) describes `itemIdentifiers` as "A list of
item identifiers affected by the action" and stops. *Adding Actions to
the Context Menu* documents the activation rule as a `SUBQUERY` over
`fileproviderItems` with `@count > 0` — the form SCR-0010 clause 18
already ships — and lists three plist keys. None is a selection cap.

The 10-item figure is not in these headers and is not in Apple's action
pages. SCR-0010 AC15 already drives a 3,000-item selection for Keep
Offline's aggregate. Capping Free Up Space at 10 would be a product
invention that disagrees with the action spec this feature depends on.

**Cost if wrong.** If Finder silently truncates a 200-item selection to
some smaller N, the run evicts N items and the result surface reports
N. Honest, incomplete, recoverable on the next invoke. If we shipped a
10-item hide, a 11-file folder would lose Free Up Space in the menu for
no reason the SDK states. The clause 7 cap is what stops a pathological
selection hanging the extension; it does not need a second, smaller,
undocumented number in front of it.

**Spec edit.** Close Q5. Append one sentence to clause 9.

Clause 9, append:

> The handler accepts the `itemIdentifiers` array Finder passed, in
> full. This feature does not impose a selection-count cap and does not
> hide the action past any N.

> **Q5 — Settled 2026-08-15.** No custom-action selection cap. Clause 7
> is the only bound. SCR-0010's multi-select rules apply unchanged.

---

## Open questions section — replacement

Replace the whole `## Open questions` block in `spec-SCR-0016.md` with:

```
## Decisions (formerly open questions)

All five were settled on 2026-08-15 in `docs/reviews/decisions-SCR-0016.md`.
Nothing below blocks planning. Where a decision and older clause wording
disagree, the decision wins.

- **Q1 — cache-ceiling hint.** Copy only; clauses 15–17 stand. Settings
  owns the rewrite of the `settings-offline.html` hint.
- **Q2 — automatic-eviction signal.** Event-driven
  `materializedItemsDidChange` + `NSFileProviderMaterializedSetDidChange`,
  then exclusion against SCR-0005 / SCR-0007 / this feature's own runs;
  30 s fallback. Presentation is SCR-0018. See clause 14.
- **Q3 — directory with unsynced descendants.**
  `nonEvictableChildren` on the directory; unwrap `underlyingErrors`.
  Empty unwrap → one `unknown` blocker on the directory. See clause 4.
- **Q4 — pre-flight on Free Up Space.** No. UserInteractions cannot name
  eviction or this action. Clause 11 stands without a sheet.
- **Q5 — selection-count cap.** None. Accept Finder's identifier list.
  Clause 7 remains the only bound.
```
