# Decisions — SCR-0017

**Date:** 2026-08-15
**What this is:** a decision pass over every Open question and both blockers in
`docs/specs/spec-SCR-0017.md`. Not a review. Adversarial findings for this spec
were already applied; this file only settles what that pass left open.
**Sources used:** shipping `MacOSX26.5.sdk` File Provider and Foundation headers
(quoted below), Google Drive v3 `files` resource (retrieved 2026-08-15), sibling
specs dated 2026-08-15, `DESIGN.md`, the two conflict mocks, and the shipped
`items` schema in `apps/macos/Sources/SyncStore/`. `docs/deep-research/` was
not consulted.
**Constraint:** decide every question. Do not defer to a human. Do not leave a
decision hanging on an experiment nobody has scheduled.

Two patterns used where they fit: a question that resolves to “do not block on
this” is a decision when the measurement cannot change the architecture; a
question that was framed wrongly is answered by saying so and answering the
right one.

After these land in the spec, nothing in SCR-0017 blocks planning.

---

## Already settled elsewhere on 2026-08-15 and not struck here

**B1 is closed.** `spec-SCR-0005.md` clause 5 and `spec-SCR-0007.md` clause 16
already agree, and `spec-SCR-0006.md` already cites that agreement.

SCR-0005 clause 5, verbatim: “For files with binary content, `contentVersion`
derives from `md5Checksum` where Drive supplies one, else `headRevisionId` …
Workspace-native files have neither component; their `contentVersion` is
defined by SCR-0011 clause 10.”

SCR-0007 clause 16, verbatim: “`contentVersion` **exactly as SCR-0005 clause 5
derives it** — `md5Checksum` where Drive supplies one, else `headRevisionId`;
Workspace-native items use SCR-0011 clause 10 — and `metadataVersion` from
Drive's monotonic `version` … This spec does **not** restate or invert that
rule.” It names SCR-0017’s B1 as the earlier inversion and withdraws it.

Google’s current `files` resource (updated 2026-07-14, read 2026-08-15) is
why that order is the one that survives:

- `md5Checksum`: “Output only. The MD5 checksum for the content of the file.
  This is only applicable to files with binary content in Google Drive.”
- `headRevisionId`: “Output only. The ID of the file's head revision. This is
  currently only available for files with binary content in Google Drive.”
- `version`: “Output only. A monotonically increasing version number for the
  file. This reflects every change made to the file on the server, even those
  not visible to the user.”

`md5Checksum` first is the only order that makes clause 1 and clause 2 the
same test: a new revision of identical bytes moves `headRevisionId` and
leaves `md5Checksum` still. Putting `headRevisionId` first would make every
such revision look like a conflict at clause 1 and then get suppressed at
clause 2. The two sibling specs already picked the order that does not do
that.

**The Drive half of Q4 is also closed.** SCR-0007 clause 19: “`filenameCollision`
is not on this list: Drive accepts duplicate and case-variant names in a
folder, so there is no Drive response to map onto it. Collision detection
belongs to SCR-0017.” Google’s `name` field, same page: “The name of the file.
This isn't necessarily unique within a folder.”

**Case-collision ownership is closed.** SCR-0005 clause 6 already owns emission
and the `fileId`-ordered local rename. SCR-0017 clauses 10–12 already restated
that and added “no Drive write.” That is not reopened here.

---

## B2 — `both kept` pill colour

**Decision.** `--bad`. Amend `menubar-conflicts.html` (`pill-lamp` → the
`--bad` pill). Do not amend `DESIGN.md`. One colour across Finder
needs-attention and the menu-bar pill.

**Reasoning.** `DESIGN.md` (the lamp reservation, read as written): “The lamp
is reserved for materialization — progress, the fill boundary, pinned state,
the primary action. Spending it on decoration spends the one thing that
means something.” A conflict pill is none of those.

`spec-SCR-0009.md` clause 4, settled 2026-08-15: “Kept-offline uses `--lamp`,
which `DESIGN.md` designates the single warm accent and reserves for
materialization and pinned state; needs-attention uses `--bad`.” Clause 15
of this spec puts needs-attention on the original item of an open conflict,
so Finder already draws this condition as `--bad`.

`spec-SCR-0018.md` clause 16 independently forbids `--lamp` on error-class
surfaces. `finder-conflict-copy.html` already draws the conflict-copy row
with `--bad`. `menubar-conflicts.html` is the only surface still on
`pill-lamp`. The mock is not authority over `DESIGN.md`; the spec already
said so and then left the fork open.

`--cool` was the other defensible reading (“both kept” is a reassurance, not
a fault). It is rejected because this spec already requires one colour
across Finder and the menu bar, and Finder’s colour for this condition is
already `--bad`. Changing SCR-0009 to match a menu-bar mock would spend the
lamp-or-cool budget on a decoration and reopen a settled spec.

**Cost if wrong.** A `--bad` pill on a row whose text says “both kept” can
read as a fault. That is a copy/craft problem, not a data-loss problem, and
it is cheaper than teaching two colours for one condition. Switching the
pill token later is a CSS class. Spending `--lamp` on it, then having to
take it back, is the reservation `DESIGN.md` exists to prevent.

**Spec edit.**

- **B2 (Context & evidence).** Replace the blocker paragraph with: “**B2 —
  settled 2026-08-15: the `both kept` pill is `--bad`.** `DESIGN.md`
  reserves `--lamp` for materialization. SCR-0009 clause 4 already pins
  needs-attention to `--bad`. Clause 15 of this spec sets that state on the
  original item, so Finder and the menu bar carry one colour. The mock
  `menubar-conflicts.html` is wrong; it is amended in the same change that
  lands this clause. `DESIGN.md` is not amended.”
- **Clause 19.** Delete “The `both kept` pill's colour is blocked on B2”
  through “whichever way B2 lands”. Replace with: “The `both kept` pill uses
  `--bad`, matching SCR-0009 clause 4 and the Finder needs-attention badge
  for the same condition. It does not use `--lamp`.”
- **Status line.** Drop “needs input (B1 and B2 below must be settled
  before planning)”. Both blockers are decided.

---

## Q1 — Do we ever offer a real diff?

**Decision.** No, not in this product as specified. Compare reveals both
files in Finder. A real diff is out of scope. Do not keep Q1 live pending
field frequency.

**Reasoning.** The question as written defers to “once we know how often
conflicts actually fire,” which is an experiment nobody has scheduled.
A1 already answered it (“not in this release”). Out of scope already lists
“A real content diff, three-way merge, or any automatic merge.” The brief’s
only open question was the same fork; the mock’s Compare button is a reveal,
not a viewer. Frequency cannot grow a diff viewer out of those sentences.
A later brief can open a new spec if the product wants one.

**Cost if wrong.** Users who wanted an in-app diff get Reveal in Finder and
open both files. Adding a viewer later does not change clauses 1–22. Shipping
a stub “Compare” that pretends to be a diff would be the lie A1 exists to
stop.

**Spec edit.**

- **A1.** Replace “Q1 keeps it live for a later one” with: “A real diff is
  out of scope for this spec and is not a live question on it.”
- **Open questions / Q1.** Delete Q1. Record under Decisions: “Compare is
  Reveal in Finder. No content diff this spec.”

---

## Q2 — Does returning the server item discard the local copy immediately?

**Decision.** No. The system unlinks the *clone URL* when the completion
handler returns, then **subsequently calls `fetchContents`** to pull the
returned `contentVersion` and replace the on-disk bytes. AC1 and AC5 keep a
settle window equal to that subsequent fetch. Do not measure this on a live
domain before planning. Clause 8’s ordering is unchanged.

**Reasoning.** The question was framed as a timing measurement. The header
already states both halves.

`NSFileProviderReplicatedExtension.h` (Conflict resolution, on `modifyItem`):

> The extension informs the system of how it wishes to resolve the conflict
> by returning the resolved metadata on the completion handler. As an
> example resolution, if the extension informs that it wishes for the remote
> version of the item to be on disk (and to ignore the local edits), it
> should return the new contentVersion in the completion handler's item.
> **The system will subsequently call fetchContents to retrieve the new
> contents and replace them on disk.**

Same file, File ownership, on `modifyItem`:

> The file at `url` is owned by the system and is **unlinked after the
> completion handler is called.** If the extension wishes to keep access to
> the content of file after calling the completion handler, it should clone
> the file in its container.

So “discard” is two different things. The clone the system handed us goes
away at completion. The user-visible file is replaced later, by
`fetchContents` of the server item we just returned. That is why clause 8
must finish the conflict-copy upload *before* the handler returns: after
return, the clone is gone and the visible file is about to be overwritten
with the server bytes. It is also why AC5 cannot assert “the local bytes
are gone the instant the handler returns.”

The architecture does not change if the subsequent fetch is fast or slow.
That is the “do not block on this” pattern. The settle window is “until
that `fetchContents` has applied,” not a number we invent.

**Cost if wrong.** If a future OS replaces the visible file synchronously
inside the completion return, AC1/AC5’s settle window is longer than it
needs to be and the tests still pass. If we had assumed immediate discard
and asserted on the next line, AC5 would flake on every current SDK. The
cheap mistake is the one the header already describes.

**Spec edit.**

- **Q2.** Replace with a Decision: “Returning the server item does not
  discard the visible local bytes at completion. The clone URL is unlinked
  then; the visible file is replaced by a subsequent `fetchContents` of the
  returned `contentVersion` (`NSFileProviderReplicatedExtension.h`, Conflict
  resolution + File ownership on `modifyItem`).”
- **AC1 and AC5.** Replace “the Q2 settle window” / “after the Q2 settle
  window” with: “after the subsequent `fetchContents` for the returned
  `contentVersion` has applied (the header’s replacement path).”
- **Clause 8.** Keep the upload-before-complete ordering. Add: “The clone
  URL the system passed in `contents` must not be the only copy of the
  local bytes at the moment the handler is called: it is unlinked on
  return. The conflict copy on Drive is that copy.”

---

## Q3 — Case-insensitive collision, and NFC/NFD

**Decision.** The question as written is the wrong one. The framework’s
collision check *is* case-insensitive — that is in the shipping header, not
in a forum post — and whether Apple’s own compare also folds NFC/NFD does
not decide the predicate. Clauses 7 and 10 compare with **case-insensitive
canonical equivalence** (`-[NSString compare:options:]` with
`NSCaseInsensitiveSearch` and **without** `NSLiteralSearch`, after
`precomposedStringWithCanonicalMapping`). They do **not** ignore
diacritics. Do not measure. Do not use `localizedStandardCompare:`.

**Reasoning.**

The base behaviour Q3 was widened to verify is already in the header.

`NSFileProviderError.h` on `NSFileProviderErrorFilenameCollision`:

> An item already exists with the same parentItemIdentifier and filename
> **(or with a filename differing only in case.)**

`NSFileProviderManager.h` on the user-visible URL:

> If an item on disk cannot be assigned the requested name (e.g. because
> the local file system has different **case collision rules** from the
> provider), one of the items can be assigned a different local name. In
> that case, the "com.apple.fileprovider.before-bounce#PX" extended
> attribute will contain the filename before collision resolution. … Such
> local names are not synced up to the provider.

`NSFileProviderTesting.h` on `NSFileProviderTestingCollisionResolution`:

> This operation causes the system to resolve a collision by rename a
> colliding item. … The renamed item will have the same parent, but a
> slightly modified name (for instance "a.txt" will be renamed to
> "a 2.txt"). This can for instance happen if the **case sensitivity of
> the local filesystem and of the provider differs.**

Clauses 10–12, AC6 and AC7 therefore rest on the SDK, not on Developer
Forums 713615. The “forum-sourced / Q3 widened” hedge in Context & evidence
comes out.

The NFC/NFD half cannot be answered by asking “does File Provider also
normalise?” because APFS will not store both forms either way. Apple’s APFS
FAQ (*Apple File System Guide*, archived, still the first-party statement
of the on-disk rule):

> APFS … is normalization-insensitive in both the case-insensitive and
> case-sensitive variants … Being normalization-insensitive ensures that
> **normalization variants of a filename cannot be created in the same
> directory**, and that a filename can be found with any of its
> normalization variants.

If we emit `café` (U+00E9) and `café` (e + U+0301) as two siblings, APFS
cannot represent both, and the system bounces one to a local-only name
(the xattr above). Measurement of File Provider’s compare cannot change
that. So the predicate includes canonical equivalence regardless of what
the framework does internally.

Foundation already has that compare. `NSString.h`:

> `NSLiteralSearch = 2, /* Exact character-by-character equivalence */`

The default compare is the non-literal, canonical one. Same header:
`locale: nil` “continues to mean canonical compare, which doesn't depend
on user's locale choice.” And:

> `localizedStandardCompare:`, added in 10.6, should be used whenever file
> names or other strings are presented in lists and tables where
> Finder-like sorting is appropriate. **The exact behavior of this method
> may be tweaked in future releases, and will be different under different
> localizations, so clients should not depend on the exact sorting order
> of the strings.**

`localizedStandardCompare:` is a sort key, not an equality predicate, and
it is locale-dependent. It is not the clause 10 function. Diacritic folding
(`NSDiacriticInsensitiveSearch`: “o-umlaut == o”) would treat `cafe` and
`café` as the same name. Drive and APFS can both store those as distinct
files, so folding them would invent collisions.

**Cost if wrong.** If File Provider’s own check is case-only and we also
fold NFC, we locally rename one extra sibling that the framework would
have accepted until APFS bounced it anyway. That is the same user-visible
outcome, under our deterministic `fileId` rule instead of “a 2.txt”. If we
had *not* folded NFC, APFS would bounce one of the pair to a name that is
not synced up, and Finder and Drive would disagree about the conflict
copy’s name. The cheap mistake is the extra local rename.

**Spec edit.**

- **Context & evidence, the forum-hedge paragraph.** Replace the sentence
  that grades clauses 10–12 / AC6 / AC7 as forum-sourced, and the sentence
  that widens Q3, with: “Case-insensitive collision is a header fact
  (`NSFileProviderErrorFilenameCollision`: ‘or with a filename differing
  only in case’). NFC/NFD is required because APFS is
  normalization-insensitive, not because the framework’s compare was
  measured.”
- **Clause 7.** After “checked **case-insensitively**” add: “under the
  same predicate as clause 10 (case-insensitive canonical equivalence;
  not diacritic-insensitive; not `localizedStandardCompare:`).”
- **Clause 10.** Replace “whose filenames are equal under case-insensitive
  comparison” with: “whose filenames compare equal under case-insensitive
  canonical equivalence: `precomposedStringWithCanonicalMapping` on both
  sides, then `compare(_:options: .caseInsensitive)` (no `.literal`, no
  `.diacriticInsensitive`).”
- **AC6.** Drop “Runs against a live domain, since the behaviour under
  test is the forum-sourced framework claim graded in Context & evidence.”
  Keep the live-domain run as a framework-integration test, justified by
  the header, not by a forum post. Add a unit case: NFC and NFD forms of
  the same letters are treated as a clause-10 collision; `cafe` and `café`
  are not.
- **Q3.** Delete from Open questions.

---

## Q4 — What does `filenameCollision` from `createItem` do?

**Decision.** On a replicated extension the system **bounces** one of the
items to a system-chosen name (e.g. `a.txt` → `a 2.txt`) and **calls
`createItemBasedOnTemplate` again**. It does not present a replace sheet.
Clause 7 stays on the **conflict-copy** path only. `createItem` must
**not** return `filenameCollision` for a Drive-legal case-variant sibling.

**Reasoning.** The question asked which of two system behaviours we would
see, and treated that as the thing that decides whether clause 7 applies
to `createItem`. Those are two different questions.

SCR-0004 requires a replicated extension. The contract is
`NSFileProviderReplicatedExtension.h`, not the older
`NSFileProviderActions.h` import API.

On `createItemBasedOnTemplate`, path collision:

> In case of path collision with an already existing item, the provider
> can either fail using -[NSError (NSFileProviderError)
> fileProviderErrorForCollisionWithItem:] or resolve the collision by
> itself (e.g. by returning an item with a different name). If the error
> is returned, **the system will try to resolve the collision by itself
> by bouncing away one of the items (renaming the item).**

Same method, Error cases:

> In case the location of the new item is already in use by another item,
> the extension can chose to either resolve the collision by moving one
> of the items away, or reject the creation with the
> NSFileProviderErrorFilenameCollision error code. In that error case,
> **the system will be responsible for resolving the collision, by
> renaming one of the colliding items. When the collision is resolved,
> the system will call createItemBasedOnTemplate again.**

`modifyItem` is the same bounce-and-retry shape (same header, Error
cases on `modifyItem`).

The *other* header, `NSFileProviderActions.h` on `importDocumentAtURL`,
says the colliding item “will be used to handle the collision, and ask
the user if she or he would like to replace the existing item.” That is
the non-replicated import path. We do not implement it. Do not take its
replace-sheet behaviour as the answer to Q4.

So: returning `filenameCollision` from `createItem` does not surface a
user choice. It makes the system rename something and call us again.

Whether clause 7 belongs on `createItem` is then a product question, and
the answer is no. Drive accepts the name (Google: “This isn't necessarily
unique within a folder”; SCR-0007 clause 19 already refused to map any
Drive response onto `filenameCollision`). If the user creates `Report.pdf`
beside an existing `report.pdf`, returning `filenameCollision` would bounce
the *new* file to `Report 2.pdf` on disk and then create that bounced name
on Drive — a rename Drive never required. The right `createItem` behaviour
is: create under the name the user typed, let SCR-0005 clause 6
disambiguate at enumeration.

Clause 7 still belongs on the conflict-copy path. That path is `files.create`,
not `createItem`. The name we pick is the name the menu bar shows (clause
16) and the name Finder will show if we do not force a bounce. A
system-chosen `a 2.txt` is not `<base> (conflicted copy — <machine> —
<d MMM>)<ext>`. We disambiguate ourselves so Drive name and Finder name
stay the same string.

**Cost if wrong.** If a future OS started presenting a replace sheet for
replicated `filenameCollision`, we still must not return that error on
`createItem` for a Drive-legal pair: a replace sheet on a case-variant
sibling would offer to destroy one of two files Drive is happy to keep.
If we had extended clause 7 onto `createItem`, every local create beside a
case-variant sibling would upload under a name the user did not type.

**Spec edit.**

- **Context & evidence, the five-row table note.** Replace “name collision
  before remote creation → `filenameCollision` → **no clause; deferred to
  Q4**” with: “name collision before remote creation is not mapped to
  `filenameCollision` (SCR-0007 clause 19; Drive names are not unique).
  Returning that error from `createItem` makes the system bounce and
  retry; this spec does not do that for Drive-legal case-variant names.
  Clause 7 remains the conflict-copy namer.”
- **After clause 7 (new sentence, same clause).** “This check is the
  conflict-copy namer. It is not a `createItem` policy. `createItem`
  does not return `NSFileProviderError.filenameCollision` because a
  Drive parent already holds a case-variant of the new name.”
- **Q4.** Delete from Open questions.

---

## Q5 — Sibling list: store or `files.list`?

**Decision.** The SCR-0001 `items` table, queried by
`(domain_id, parent_id)`. No `files.list` on the conflict path.

**Reasoning.** The sibling list is already resident. The shipped schema
(`apps/macos/Sources/SyncStore/Migrations.swift`) has `items.name`,
`items.parent_id`, primary key `(domain_id, file_id)`, and index
`items_on_domain_parent_file` on `(domain_id, parent_id, file_id)`.
`StoreReading.itemPage(domainId:parentId:after:limit:)` already pages
that index. SCR-0001 clause 5 is the requirement that put `parent id`
and `name` on the row; SCR-0005 is what writes those rows.

A `files.list` is 100 quota units and another network round-trip inside
the `modifyItem` handler that clause 8 is already holding open for an
upload (see Q6). Conflicts are rare (A6). A stale or incomplete parent
page can miss a sibling; Drive will still accept the name (Q4 / Google
`name`), and SCR-0005 clause 6 will locally disambiguate on the next
enumeration. That is a possible Finder-vs-Drive name disagreement on
one conflict copy, not data loss, and it is cheaper than a 100-unit
list on every conflict.

Do not invent a “refresh the parent if the page looks thin” branch
until a real miss shows up. That would be the experiment this pass is
not allowed to wait on, and it would not change the default.

**Cost if wrong.** A conflict copy whose name case-collides with a
sibling created after the last enumeration lands on Drive under our
intended name and appears in Finder under a clause-6 local rename.
The menu bar shows the Drive name (clause 16). Recoverable by a later
disambiguator on the next conflict the same day (clause 7), or by
living with the local bounce. Spending `files.list` on every conflict
to prevent that also lengthens the handler Q6 is trying not to starve.

**Spec edit.**

- **Clause 7.** After the uniqueness check, add: “The sibling set is
  the SCR-0001 `items` rows for that `(domain_id, parent_id)`, already
  indexed as `items_on_domain_parent_file`. This clause does not issue
  `files.list`.”
- **Q5.** Delete from Open questions.

---

## Q6 — How long may `modifyItem` block?

**Decision.** There is no numeric deadline in the SDK, and this spec
does not invent one. The system grants enough time to upload when
content is passed, interrupts if progress stops or the upload takes an
unexpectedly long time, and then **cancels the `Progress`**. The
extension completes quickly on that cancel via the existing clause 8
failure path (`localVersionConflictingWithServer`, local bytes kept).
The `Progress` returned from `modifyItem` **includes the conflict-copy
upload**. Do not run a 1 MB–5 GB live-domain timing study before
planning.

**Reasoning.** The question asked for a number. The header refuses to
give one and then tells us what happens instead. That is the question
that was actually live.

`NSFileProviderReplicatedExtension.h`, Execution time on `modifyItem`:

> The system will grant enough time to the extension to upload the file
> if content is passed to the call, otherwise the call is expected to
> completed within a few seconds. The system will interrupt the call if
> it stops making progress or if upload takes an unexpectedly long time.
> In that case, the system will call `cancel` on the progress. The
> extension is then expected to quickly call the completion handler.

Same method, just above:

> The progress returned by modifyItem is expected to include the upload
> progress if any, even if the provider chose to call the completion
> handler before the upload finishes.

`createItemBasedOnTemplate` carries the identical Execution time
paragraph.

So: no seconds figure, no size figure, no “scales with” knob we set.
Progress is the knob. A silent multi-gigabyte conflict-copy upload with
a stuck `Progress` is what gets cancelled. A `Progress` that reports the
conflict-copy bytes is what the header says we should return.

The same header also allows completing *before* the upload finishes
(“as soon as the metadata have been stored in a local database”). We do
not take that option on the conflict path. Q2’s clone-unlink plus R2
(returning the server item before the conflict copy is durable) forbid
it. Completing early would be the data-loss bug. Completing late with
visible progress is what the Execution time block describes.

R7’s “measure 1 MB to 5 GB on a live domain” is the unscheduled
experiment. Measurement can tell us how often cancel fires. It cannot
change clause 8’s ordering, the Progress requirement, or the cancel
mapping. Do not block.

**Cost if wrong.** If the system is more patient than “unexpectedly long”
and never cancels, we have held a handler for a large upload — which is
what the header says it will grant time for — and the user still has
both files. If the system is less patient and cancels a 5 GB
conflict-copy mid-way, clause 8 already keeps the local bytes and
retries; the user sees a conflict that has not yet sprouted a Drive
copy, then a retry. If we had invented a 30 s cap and returned the
server item when it expired, that is R2.

**Spec edit.**

- **Clause 8.** After the existing ordering sentence, add: “The
  `Progress` returned from this `modifyItem` includes the conflict-copy
  upload and reports byte progress on it. If the system cancels that
  `Progress` (Execution time: interrupt when progress stops or the
  upload takes an unexpectedly long time), the handler completes with
  `NSFileProviderError.localVersionConflictingWithServer` and does not
  return the server item, same as any other upload failure. This spec
  does not complete `modifyItem` before the conflict copy is confirmed
  on Drive.”
- **R7.** Replace the “measure the handler’s wall-clock hold … **Q6**
  is the measurement” close with: “There is no documented numeric
  deadline (`NSFileProviderReplicatedExtension.h`, Execution time on
  `modifyItem`). The system cancels `Progress` if the upload stalls or
  takes an unexpectedly long time. That cancel is the clause 8 failure
  path. Progress reporting on the conflict-copy upload is the
  mitigation; a size ceiling is not.”
- **Q6.** Delete from Open questions. The parenthetical about the
  earlier createdTime Q6 stays out; that question remains gone.

---

## Replacement for the spec’s Open questions section

```
## Decisions (formerly open questions)

Settled 2026-08-15 in `docs/reviews/decisions-SCR-0017.md`. Nothing below
blocks planning. Where a decision and earlier wording disagree, the
decision wins.

- **B1 — `contentVersion` order.** Already settled in SCR-0005 clause 5
  and SCR-0007 clause 16: `md5Checksum` where Drive supplies one, else
  `headRevisionId`; Workspace-native items use SCR-0011 clause 10. This
  spec adopts that formula. It does not invent a third.
- **B2 — `both kept` pill.** `--bad`. The mock’s `pill-lamp` is wrong.
  `DESIGN.md` is not amended.
- **Q1 — real diff.** No. Compare is Reveal in Finder. Out of scope.
- **Q2 — when the local copy goes.** Clone URL unlinked at completion;
  visible file replaced by a subsequent `fetchContents` of the returned
  `contentVersion`. AC1/AC5 wait for that fetch. Clause 8 unchanged.
- **Q3 — case and NFC.** Case-insensitive collision is a header fact.
  The equality predicate is case-insensitive canonical equivalence, not
  diacritic-insensitive, not `localizedStandardCompare:`.
- **Q4 — `filenameCollision` from `createItem`.** The system bounces
  and retries. Clause 7 is the conflict-copy namer only; `createItem`
  does not return this error for a Drive-legal case-variant sibling.
- **Q5 — sibling list.** SCR-0001 `items` by `(domain_id, parent_id)`.
  No `files.list`.
- **Q6 — handler deadline.** None documented. Progress includes the
  conflict-copy upload; cancel is the clause 8 failure path.
```

## Status line replacement

```
- **Status:** Triaged — ready to plan (B1, B2, Q1–Q6 settled in
  `docs/reviews/decisions-SCR-0017.md`)
```

## Clause 1 and clause 9 (B1 placeholder)

**Clause 1.** Delete “Until B1 is settled this clause is unimplementable
as stated.” Replace the canonical-derivation sentence with: “The
comparison uses the SCR-0005 clause 5 / SCR-0007 clause 16 formula:
`contentVersion` from `md5Checksum` where Drive supplies one, else
`headRevisionId`. Workspace-native items never enter this clause
(clause 13).”

**Clause 9.** Replace “the canonical derivation settled under B1” with
“the same SCR-0005 clause 5 / SCR-0007 clause 16 formula clause 1 uses.”
