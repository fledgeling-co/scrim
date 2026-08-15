# Out-of-family spec review — SCR-0010

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the spec's own Review log records that the only adversarial
pass was in-family (Claude reviewing Claude) and asks for an out-of-family
re-run before the spec is treated as evidence-complete. Codex (`gpt-5.6-sol`)
is rate-limited until 2026-08-20. This lane is not Codex but it is outside
Claude's family, which is the property that pass was buying. Recorded as a
substitution, not as the original gate.
**Date:** 2026-08-15
**Scope:** `docs/specs/spec-SCR-0010.md` in full, plus `spec-SCR-0001.md`,
`spec-SCR-0004.md`, `spec-SCR-0005.md`, `spec-SCR-0006.md`, `spec-SCR-0008.md`,
`spec-SCR-0009.md`, `spec-SCR-0011.md`, `spec-SCR-0015.md`, `spec-SCR-0016.md`,
`spec-SCR-0017.md`, `spec-SCR-0018.md`, `DESIGN.md`,
`design/mocks/html/finder-context-menu.html`,
`design/mocks/html/finder-preflight-alert.html`, Google Drive v3 `files`
(`webViewLink`, retrieved 2026-08-15), Apple's
[Adding Actions to the Context Menu](https://developer.apple.com/documentation/fileproviderui/adding-actions-to-the-context-menu)
(markdown source, retrieved 2026-08-15), and the shipping
`MacOSX26.5.sdk` headers
`FileProvider.framework/Headers/{NSFileProviderReplicatedExtension,NSFileProviderItem,NSFileProviderDefines}.h`
and `FileProviderUI.framework/Headers/{FPUIActionExtensionViewController,FPUIActionExtensionContext}.h`.

---

## Job 1 — Refute

### Header and Drive claims that are correct

These were re-read from the shipping headers and from Google's `files`
resource, not from the spec's paraphrase or the research corpus.

- **The three action keys.** Apple's page lists exactly
  `NSExtensionFileProviderActionIdentifier`,
  `NSExtensionFileProviderActionName` (localizable), and
  `NSExtensionFileProviderActionActivationRule`. R1 and R2 match. A missing
  or empty predicate hides the action; `TRUEPREDICATE` is the documented
  always-show value.
- **Routing is by declaring target.** The same page: actions declared in the
  File Provider UI extension instantiate
  `FPUIActionExtensionViewController`; actions declared in the File Provider
  extension run `performAction` "without presenting any additional UI
  elements." R5's "declared exactly once" and "host is never a declaring
  target" are right. The dual-path use of one identifier is not — Finding 2.
- **Predicate evaluation is presence, not enablement.** Apple's body text:
  true → the menu includes the action; false → it does not. The page's
  heading says "Enable and Disable"; the mechanism does not grey an item
  out. Q3's assumption is correct.
- **`userInfo` value types.** `NSFileProviderItem.h`: "All values for this
  dictionary must be of type String, Number, Bool or Date." R6's booleans
  are legal. R-d's ban on strings in `userInfo` is a size choice, not a
  type constraint.
- **`performAction` Swift name.** The importer name
  `performAction(identifier:onItemsWithIdentifiers:completionHandler:)`
  matches `NSFileProviderReplicatedExtension.h` 1135–1138. The header
  also returns `NSProgress`; cancellation is
  `NSUserCancelledError` on that progress. R19/AC5 only count the
  completion handler. Compiles only if the return is added; the
  cancel path is untested, not a false API name.
- **FPUI terminate calls.** `completeRequest()` / `cancelRequestWithError:`
  exist; the latter requires `FPUIErrorDomain` and an
  `FPUIExtensionErrorCode`. R23's "exactly one of" is right. R11's use of
  `completeRequest()` for an acknowledge-only sheet is the successful
  path, not a cancel.
- **CustomAction availability.** `FILEPROVIDER_API_AVAILABILITY_V3_IOS` is
  `macos(11.0)`. `FPUIActionExtensionViewController` is `macos(10.15)`.
  R32's "both predate 14" is right.
- **`webViewLink`.** Drive v3 files resource, retrieved 2026-08-15:
  "Output only. A link for opening the file in a relevant Google editor or
  viewer in a browser." R9's refusal to synthesise
  `https://drive.google.com/…` from a `fileId` is the right reading.
  `resourceKey` is a separate output-only field ("A key needed to access
  the item via a shared link"); persist the API's `webViewLink` rather
  than composing one.
- **Workspace docs are not blobs.** SCR-0006 clause 15 and SCR-0015 R10
  already skip them. That half of R11 (do not download) agrees with both.

### Findings

**1. R10 / R11 contradict SCR-0011 clause 13, and AC3 / AC6 cannot
discriminate the two.**

R10: "Rule matches items where `app.scrim.isPinned == NO` (Workspace docs
included, per R11)."

R11: "Invoking Keep Offline on a selection containing a Workspace doc does
not attempt a download. It routes to the FileProviderUI extension, which
presents the explanation from the mock ("A Google Doc has no file to
download") and finishes with `completeRequest()`."

SCR-0011 clause 13: "Keep Offline never applies to a Workspace-native
item. … On a selection containing only Workspace-native items the
predicate matches nothing and the action is absent."

SCR-0011's matching AC: "Keep Offline's activation predicate evaluates
false for every Workspace-native item as clause 1 defines it."

SCR-0011 clause 14 then assigns the hide-not-grey outcome to this spec:
"the shipped menu omits Keep Offline where the mock greys it. That is a
known mock-vs-build divergence, owned by Open question 2 and SCR-0010."

One reading ships a menu item on a Google Doc and explains on click
(`DESIGN.md` §"What the interface must never imply" — "That a Google Doc
is a file you can edit offline"). The other hides it and puts the
explanation in Settings. They cannot both be implemented. AC3 asks for
"the expected visible/hidden result" for "a Workspace doc" without
stating which expected; a table written from either spec passes. AC6
asserts the show-and-explain path only.

SCR-0011's lint AC also denylists `"offline"` in any string reachable
from a Workspace-native item. The action name "Keep Offline" is that
string if R10/R11 ship.

Mixed selections already agree (pin the blobs, name the skipped docs).
The fight is the pure-Workspace selection.

**Correction.** Keep R11. Amend SCR-0011 clause 13 (in that spec's next
edit) so a *pure* Workspace selection still matches and R11's sheet
runs. Narrow SCR-0011's lint denylist so the action *name* is allowed
and the *explanation* is what must not say the doc can be edited
offline. Rewrite AC3's Workspace row as: the action is visible; invoke
produces zero `fetchContents` and ends in `completeRequest()` (AC6).

Replacement for **R10** last sentence:

> Workspace docs are included so R11 can explain. This overrides
> SCR-0011 clause 13's "predicate matches nothing" on a
> Workspace-only selection. Mixed selections still pin only blob
> items (R11 and SCR-0011 clause 13 already agree on that half).

**2. R5, R11, R24, R26 and R27 give one identifier two receivers.
Apple's page allows one.**

R5: "Actions are declared in the target whose process **receives** the
invocation: fire-and-forget in the File Provider extension, UI-bearing
in the FileProviderUI extension. An action is declared exactly once."

R10 inventories Keep Offline with the fire-and-forget actions. R11 then
"routes to the FileProviderUI extension." R24 declares a plist pre-flight
against the same identifier. R26 / R27 "route to the FileProviderUI
extension" from Keep Offline's handler when the selection aggregate
crosses a threshold.

Apple's routing rule (Job 1, bullet 2) is: the declaring target *is*
the receiver. There is no hand-off from `performAction` into
`prepare(forAction:)`. Declaring the identifier in both targets
contradicts "exactly once." Declaring it only in the File Provider
extension makes R11/R26/R27's UI unreachable. Declaring it only in
FileProviderUI makes every Keep Offline invocation a UI action — which
is allowed, and is what the FPUI header already requires: "Provide some
sort of feedback, even if the action doesn't require interaction."

**Correction.** Declare `app.scrim.action.keepOffline` only in the
FileProviderUI extension. Every invoke goes through
`prepare(forAction:itemIdentifiers:)`. Small blob pins present a
brief confirmation and `completeRequest()`. Workspace-only selections
present R11. Warn/block aggregates present R25/R28. Cancel is
`cancelRequest(withError:)` with `FPUIErrorDomain` /
`FPUIExtensionErrorCodeUserCancelled` (R23, Q10).

Replace R11's "routes to the FileProviderUI extension" with "is
declared there (R5), so the same controller presents the explanation."
Delete the "route to FileProviderUI from the File Provider handler"
sentences in R26 and R27.

**3. R24–R27 and Q2 describe a plist pre-flight on a custom action.
The shipping SDK and Apple's action page do not have one.**

R24: "A pre-flight alert is declared in `Info.plist` against
`app.scrim.action.keepOffline`, with its activation criterion testing
`app.scrim.needsPinPreflight == YES`."

Context: "Pre-flight alerts are a real integration point from WWDC21:
'allow you to warn the user before they take an action which may have
unintended consequences. The alert UI and the criteria to activate the
alert are configured in the Info.plist as well'."

Apple's *Adding Actions to the Context Menu* lists three keys and
stops. No alert dictionary, no substitution surface, no per-action
pre-flight. The Info.plist alert the WWDC line is pointing at is
`NSFileProviderUserInteractions` in `NSFileProviderItem.h` 612–672.
Its `action` values are the closed set `Move` / `MoveOut` / `MoveIn` /
`Copy` / `CopyOut` / `CopyIn` / `Trash` / `Create` / `Delete` /
`ExcludeFromSync` / `Rename`. Its `Alert` substitutions are
`matchingItemsCount`, `firstMatchingItem.filename`, and the other
count/item tokens in that comment — not `userInfo` byte totals, and
not a custom-action identifier. `needsPinPreflight == YES` cannot be
an activation criterion for that mechanism, because Keep Offline is
not one of those `action` strings.

Q2 ("does the plist pre-flight support `NSStringFormat` from
`userInfo`?") is the wrong question: there is no custom-action plist
alert to interpolate into. AC9(b) ("substitution values passed to the
alert configuration") asserts against an API that is not in the
header or the action page. The corpus applied a UserInteractions
sentence to custom actions; this spec inherited it.

R26 already admits the plist route cannot cover a multi-item
selection and puts FileProviderUI on the critical path. Finding 2
puts every Keep Offline invoke on that path anyway.

**Correction.** Delete R24 and the plist-alert half of R27 and AC9(b).
R25/R26/R28 stay, all presented by the FileProviderUI controller
Finding 2 requires. Q2 is settled in Job 2: there is no such
interpolation, because there is no such alert.

**4. R16 contradicts SCR-0011 clause 16 on both the predicate and
the process.**

R16: "`app.scrim.action.exportCopy` — "Export Copy…". Rule matches
`app.scrim.isWorkspaceDoc == YES`. UI-bearing (format choice) —
declared in the FileProviderUI extension; delegates the export
itself to SCR-0011."

SCR-0011 clause 16: "The Finder custom action **Export Copy…** appears
on a Workspace-native item only when Drive reports at least one export
target for its MIME type. … each Workspace-native item carries a
boolean `userInfo` key (`scrim.fledgeling.app.canExport`) that the activation
predicate tests. The action signals the host app, which presents the
export sheet; the extension presents no UI."

Two clauses, two predicates (`isWorkspaceDoc` vs `canExport`), two
namespaces (`app.scrim.*` vs `scrim.fledgeling.app.*`), two processes
(FileProviderUI vs host). SCR-0011's AC ("Export Copy is absent from
the menu for an item whose stored `canExport` `userInfo` key is
false") cannot pass against R16: a Workspace type with an empty
`exportFormats` row still matches `isWorkspaceDoc`.

**Correction.** This spec owns the declaration. The predicate is
`app.scrim.canExport == YES` (drop the `.mac.` infix so it sits in
R6's `app.scrim.*` set). `canExport` is derived from the account's
cached `about.get exportFormats` (SCR-0011 already fetches that)
ANDed with `isWorkspaceDoc`. The action stays declared in
FileProviderUI; SCR-0011 supplies the sheet's contents, not a second
host-presented sheet and not a "signals the host" dispatch. Amend
SCR-0011 clause 16 in its own change so the extension *does* present
UI and so the key name matches.

Replacement for **R16**:

> 16. `app.scrim.action.exportCopy` — "Export Copy…". Rule matches
>     `app.scrim.canExport == YES`. UI-bearing — declared in the
>     FileProviderUI extension. The controller presents SCR-0011's
>     format sheet and delegates the export stream to SCR-0011. An
>     item with `isWorkspaceDoc == YES` and `canExport == NO` does
>     not show the action.

**5. R6's "exactly seven keys, shared with SCR-0009" is a contract
neither neighbour has.**

R6: "a `userInfo` dictionary carrying **exactly** these seven boolean
keys: `app.scrim.isPinned` … `app.scrim.needsPinPreflight`. The set is
closed, not a minimum: … SCR-0009 declares that decoration
`LocalizedTitle` reads *this same* dictionary and that every key it
references "shall be populated by the extension". An eighth key is a
change to a contract two specs share…"

SCR-0009 clause 14 ships *literal* titles unless its Q4 resolves;
decorations themselves resolve from the durable pin set and error
rows (clauses 8 and 10), not from `userInfo`. It never names these
seven keys and never says every referenced key "shall be populated."

SCR-0011 clause 16 already adds an eighth key,
`scrim.fledgeling.app.canExport`. Finding 4 keeps that key (renamed). The
closed set as written forbids the predicate SCR-0011's AC requires.

`isPinRoot` is in the seven and is tested by no rule in this spec
and no decoration in SCR-0009. Under R-d it is paid for on every
enumerated item for nothing.

**Correction.** R6 is this spec's predicate dictionary, not a
cross-spec lock. Required keys: `isPinned` (or the inherited form
in Finding 6), `isWorkspaceDoc`, `hasLocalContent`, `hasConflict`,
`hasFailedItems`, `needsPinPreflight`, `canExport`. Drop
`isPinRoot` unless a later spec names a reader. SCR-0009 continues
to resolve badges from the store.

**6. R6 flattens ancestor pin state onto every descendant. The
header already has `.inherited` / `resolvedUserInfo` for that.**

R6: "`app.scrim.isPinned` (this item or an ancestor holds an explicit
pin)"

`NSFileProviderItem.h` 578–606: any `userInfo` key ending in
`.inherited` is visible on descendants as `inheritedUserInfo`, and
`resolvedUserInfo` is the merge of inherited and own `.inherited`
keys. Action predicates are in the audience of that comment
("accessible to FileProviderUI and non-UI action predicates").

R-c then requires republishing every descendant when a folder is
pinned, and R-d prices seven booleans on 100k items. Pinning a
10k-child folder is a 10k-item metadata burst the header's
inheritance exists to avoid. Set `app.scrim.isPinned.inherited = YES`
on the pin root only; Keep Offline's rule becomes
`$fileproviderItem.resolvedUserInfo."app.scrim.isPinned.inherited" != YES`
(and the same for Free Up Space's `isPinned` disjunct). Descendants
need no republish when a root is pinned.

**Correction.** Switch the pin key to the `.inherited` form and
point R10 / R12 / R24's criteria at `resolvedUserInfo`. R-c still
applies to the non-inherited keys (`hasLocalContent`,
`hasConflict`, `hasFailedItems`, `needsPinPreflight`, `canExport`).

**7. R13 delegates Retry to SCR-0018. SCR-0018's out-of-scope list
hands retry to SCR-0007, which has no menu handler.**

R13: "`app.scrim.action.retryFailed` — a statically-titled "Retry
Failed Items". … Fire-and-forget; delegates to SCR-0018."

SCR-0018 Out of scope: "Retry/upload machinery itself (resumable
sessions, 4xx-restarts-the-upload) — SCR-0007."

SCR-0008 clause 11 already enqueues `retry` as a host-legal
`commands` row (`retryTransfer` is representable in SCR-0001 R13).
SCR-0007 owns the failed → queued transition. Nothing in SCR-0018
accepts a Finder identifier set.

A `performAction` that "delegates to SCR-0018" has no specified
callee. AC5 will still see one completion.

**Correction.**

> 13. `app.scrim.action.retryFailed` — a statically-titled "Retry
>     Failed Items". Rule matches `app.scrim.hasFailedItems == YES`,
>     where that key is true on an item that itself has a
>     non-terminal failed transfer *or* is a folder with at least
>     one such descendant (the mock's folder specimen).
>     Fire-and-forget. The handler enqueues one `retryTransfer`
>     command per failed item in the selection (the same command
>     SCR-0008 clause 11 uses) and completes. SCR-0007 executes the
>     rows. SCR-0018 is not on this path.

**8. AC9, AC10, AC11 and AC15 pass vacuously against a pin set no
shipping spec writes.**

The spec already names this as Q9. It is still a gate on a spec
marked ready to plan.

AC10: "schedules no downloads and leaves the pin set unchanged."
AC11: "leaves the pin set and the download queue unchanged."
An empty pin set compared to itself is unchanged. Nothing in
SCR-0001's `pins` table is written by a feature that ships (SCR-0015
R22: "Neither arm's code is promoted into the shipping feature";
SCR-0016 Depends on: "SCR-0015 (pin set and content policy)"). The
criteria go green the day the empty-store fixture is written.

AC9's "same byte and item counts the pin set computes" has the same
hole, plus A4: "Recursive subtree size is already available from
the durable store" and, in the next sentence, "It is not named in
SCR-0001 or SCR-0005 either." SCR-0001 R17 returns *pinned
occupancy* (resident local bytes of pin roots), which is the wrong
quantity for a pre-flight of what *will be* downloaded.

**Correction.** These four criteria do not gate this spec. They
gate the production pin feature (Job 2, Q9 → SCR-0019). What gates
here is: the FileProviderUI controller is handed a view model
carrying byte count, item count, and free-space-after, and the
warn/block branch is taken from those numbers (AC9(a) already
says this); a cancelled path writes zero pin rows and zero
transfer rows (AC14 already says this). Move the store-equality
half of AC10/AC11/AC15 to SCR-0019.

### Requirements with no covering AC (not otherwise above)

- **R12's unpin.** SCR-0016 clause 11: Free Up Space on a pinned
  item first clears the pin. R12's predicate includes
  `isPinned == YES` and never says so. No AC here asserts the pin
  is gone; that is 0016 AC11, and it is invisible to a planner of
  *this* spec. Add one sentence to R12 pointing at 0016 clause 11.
- **R20 (do not block on network).** AC5 counts completion-handler
  calls. It does not fail a handler that holds the completion open
  across a `files.get`. A spy on "completion returned before any
  HTTP task finishes" is the missing half.
- **R25 copy** ("resumes across sleep and restart", button "Keep
  offline" not "OK"). AC9 asserts counts, not copy.
- **R4** (`InfoPlist.strings`) and **R30** (FileProviderUI target
  in `project.yml`). Acceptable as plan/device checks; they are
  not gated here.
- **R18 grouping.** Depends on Q6; Job 2 drops the group claim.

### Not defects

- R1–R2, the `TRUEPREDICATE` rule, and AC1/AC2 (including the
  Objective-C exception shim) are the right shape for the silent
  hide-the-action failure R-e names.
- R3's "userInfo keys only" is correctly labelled a Scrim rule.
  Apple's page allows any `NSFileProviderItem` property.
- R9's no-synthesised-URL rule. Correct against Google's field.
- R14/R15 "must not materialize." Right, and AC7/AC8's
  `fetchContents` spies are the right assertion.
- R17's "must not imply that choosing deletes the other version"
  matches `DESIGN.md` and SCR-0017.
- R31 / AC13 (no testing-mode in release). Matches SCR-0015 AC14.
- R32 (macOS 14 floor vs "target the macOS 15 API set"). Right
  reading of `SYNTHESIS.md`.
- Share… as Finder's item, keyboard shortcuts as mock decoration.
  Both correctly out of scope.
- The three mock-divergence cases. Case 1 is the R11 product call.
  Cases 2 and 3 are honest. Case 3 (no interpolated action title)
  matches Apple's three-key table.

---

## Job 2 — Open questions, decided

None of these wait on a human. Each decision is the one I would
implement tomorrow.

### Q1 — Pre-flight thresholds

**Decision.** A3 ships. Warn at ≥ 5 GB or ≥ 2,000 pinnable items;
block when the download would leave less than 10 GB free. No
Settings control. No fraction-of-free-disk.

**Reasoning.** The mock's block specimen is 41.8 GB wanted, 12 GB
free — that is a "does not fit" block, which A3 already produces,
plus the 10 GB reserve. `settings-offline.html` has no control.
A fraction of free disk makes the same folder warn on one Mac and
not on another; the mock's numbers are absolute. Constants in one
place (A3 already) are enough to retune after the first real
account.

**Cost if wrong.** A 3 GB pin on a disk with 12 GB free is blocked
(remaining 9 < 10). That is conservative, not destructive; the
user frees space or picks a smaller folder. Raising the reserve
later is a constant change. Shipping without a block, then filling
a disk, is the `DESIGN.md` failure A3 exists to prevent.

**Spec edit.** Confirm A3 as decided, not "pending owner
confirmation." Delete Q1. AC10/AC15 assert against these numbers
once they move to SCR-0019; the FileProviderUI view-model branch
in this spec uses the same constants.

### Q2 — Plist-alert interpolation

**Decision.** There is no custom-action plist alert. Do not ship
one. Do not run a device test to "discover" interpolation.

**Reasoning.** Finding 3. Apple's action page has three keys.
`NSFileProviderUserInteractions` cannot name
`app.scrim.action.keepOffline`. R26 already forces FileProviderUI
for multi-item selections; Finding 2 forces it for every Keep
Offline invoke.

**Cost if wrong.** If a future SDK adds a custom-action alert, we
have a working FileProviderUI sheet and can add the plist route as
an optimisation. If we ship a static plist alert with a
placeholder number, we ship the lie R27 already forbids.

**Spec edit.** Delete Q2, R24, R27, and AC9(b). Keep R25/R26/R28
as FileProviderUI content.

### Q3 — Disabled vs absent

**Decision.** No disabled state. R11 stands (show Keep Offline on
a Workspace doc, explain on invoke). R10/R12 hide the no-op cases
(already pinned; nothing local and not pinned).

**Reasoning.** Apple's page evaluates the predicate to include or
omit. The heading's "Enable and Disable" is not a third state.
R11 is the `DESIGN.md` correction; SCR-0011 clause 13 is the one
that changes (Finding 1).

**Cost if wrong.** If a later SDK grows a disabled style, we can
switch R10/R11/R12 to it and redraw the mock. Shipping hidden
Keep Offline on a Doc teaches the false model `DESIGN.md` forbids.

**Spec edit.** Delete Q3. Record in R11: "No disabled style is
documented; presence plus the sheet is the shipped correction."

### Q4 — Interpolated action titles

**Decision.** No. "Retry Failed Items" stays static.

**Reasoning.** Apple's table gives `NSExtensionFileProviderActionName`
as a localizable string. The `NSStringFormat` /
`NSStringFormatValues` pair is documented for decoration
`LocalizedTitle` (`NSFileProviderItemDecoration.h` 29–36), not for
action names. R13 is already right.

**Cost if wrong.** A live count in the title would match the mock.
A static title plus a count on the result surface (R13) still
names the work. Harmless.

**Spec edit.** Delete Q4. R13 unchanged.

### Q5 — Pasteboard and `NSWorkspace` from the extension

**Decision.** Split. `NSPasteboard.general` is written from
`performAction` in the File Provider extension. Opening a URL is
not attempted from that process. Open in Google Drive is declared
in FileProviderUI and calls `-[NSExtensionContext openURL:completionHandler:]`
("Asks the host to open a URL on the extension's behalf",
`NSExtensionContext.h` 24–25). `FPUIActionExtensionContext`
inherits it and does not mark it unavailable (it *does* mark
`completeRequestReturningItems` unavailable).

**Reasoning.** Sandboxed macOS processes write the general
pasteboard without a special entitlement; Copy Drive Link is the
fire-and-forget action the research already placed in
`performAction`. `NSWorkspace` URL activation from
`fileproviderd` is the assumption R21 was right to distrust.
FileProviderUI already has an `NSExtensionContext`; asking Finder
to open the stored `webViewLink` does not require the menu-bar
host to be running, which is the failure R22 / R-g currently
bake in.

**Cost if wrong.** If the pasteboard write is denied, Copy fails
closed (R22's user-visible error, no stale pasteboard) and we add
the SCR-0008 request row for that one action. If `openURL` is
inert in FileProviderUI, same fallback for Open only. Neither
failure silently succeeds. The cost of the spec's current
assumption — two of seven actions die when the user quits the
menu bar, against `DESIGN.md` §"What the interface must never
imply" — is larger.

**Spec edit.** Replace R21 and R22:

> 21. `app.scrim.action.copyDriveLink` is declared in the File
>     Provider extension. `performAction` writes the stored
>     `webViewLink` to `NSPasteboard.general` and completes. It
>     does not call the host.
> 22. `app.scrim.action.openInDrive` is declared in the
>     FileProviderUI extension. `prepare(forAction:itemIdentifiers:)`
>     reads the stored `webViewLink` and calls
>     `extensionContext.open(url)`. On `success == false`, or if
>     the field is absent (R9), it presents a user-visible error
>     naming the item and finishes with `completeRequest()`.
>     It does not launch the menu-bar host and does not call
>     `NSWorkspace` from the File Provider extension.

AC7's pasteboard half stays device-gated. AC8 grows: the FPUI
controller issued `open` with that URL and issued zero
`fetchContents`. AC16 is rewritten as: a failed `open` (or a
denied pasteboard write, if Q5's pasteboard arm is wrong) shows
the error and leaves the pasteboard unmodified; it is not a
"host unreachable" test.

### Q6 — Declaration order and separators

**Decision.** The three-group layout is unachievable as specified.
R18's separation clause reduces to naming and copy. Do not block.

**Reasoning.** Apple's action dictionary has three keys. There is
no group, separator, or priority key in the header or the page.
Declaration order is undocumented. R18 already says "if it does
not, this requirement reduces to naming and copy." Take that
arm now.

**Cost if wrong.** If the system does honour order, we can
reorder the plist later. Shipping with Keep Offline and Free Up
Space adjacent is the mock; `DESIGN.md` forbids styling them as
a pair, which is copy and placement of *other* items
(Copy / Open / Export sit between or around them), not a
separator we cannot draw.

**Spec edit.** Replace R18's last two sentences with:

> A mixed selection can show Keep Offline and Free Up Space
> together. They are not named as each other's counterpart, and
> neither action's copy refers to the other. Plist order is not
> a grouping mechanism; no separator is declared.

Delete Q6.

### Q7 — Extension→host channel

**Decision.** This spec does not need a new channel. SCR-0008
owns Darwin + App Group request rows *if* Q5's device check
fails for pasteboard or `openURL`. Until then, R21/R22 as
rewritten in Q5 stand. Do not invent a fourth IPC path.

**Reasoning.** Finding 2 and Q5 remove the two actions that
created the gap. SCR-0016 A4 already uses Darwin + the store for
extension→host *results*; SCR-0008 clause 11 already uses
`commands` for host→extension intent. A "please copy this
string" request is the same shape, and 0008 is the owner if it
is ever needed. SCR-0008's `NSFileProviderServicing` pair stays
host→extension; we do not invert it.

**Cost if wrong.** If both Q5 arms fail on device, Copy and Open
are blocked until SCR-0008 adds the request row. That is a
sequencing cost, not a lost-work cost. Building a one-off
channel in this spec would duplicate 0008 and leave two owners.

**Spec edit.** Delete Q7. Replace A2's withdrawn note with:
"No extension→host channel is required for the shipped dispatch.
If Q5's device check fails, the request row is SCR-0008's."

### Q8 — `webViewLink` persistence

**Decision.** SCR-0005 adds `webViewLink` (and `resourceKey`) to
the items row and to its `files.list` / `changes.list` `fields`
selection. This spec does not carry a sidecar. SCR-0011 clause 3
already needs the same field for the stub's `url`.

**Reasoning.** SCR-0001 R5 and SCR-0005 clause 5 do not name
`webViewLink`. Drive will not return it unless it is in `fields`
(SCR-0005 currently specifies no `fields` mask at all; SCR-0009
clause 12 already placed that obligation on 0005). A sidecar
here would be a second copy of a field 0011 must persist anyway.
`resourceKey` travels with the file; store it, but still open
the API's `webViewLink` rather than composing a URL (R9).

**Cost if wrong.** Extra column on 100k rows is cheap next to
R-d's per-item `userInfo`. If Drive ever stops returning
`webViewLink` on list, R9's "absent → user-visible error" is
the honest failure; a sidecar would not have the value either.

**Spec edit.** Replace Q8 and the first sentence of R9 with:

> 9. SCR-0005 persists each item's Drive `webViewLink` (and
>    `resourceKey`) on the items row, requested in the same
>    `fields` selection SCR-0009 clause 12 already requires
>    0005 to grow. R14 and R15 read that column. No sidecar.

### Q9 — Who productionises pinning

**Decision.** Allocate **SCR-0019** — production Keep Offline
(the pin set, `contentPolicy` / queue as SCR-0015 decides, the
pre-flight numbers, durable resume). SCR-0015 stays the spike.
This spec declares the action and presents the FileProviderUI
gate; it does not write the pin set.

**Reasoning.** The spec is right that 0015 ships nothing
user-facing (0015 summary and R22) and that `LEDGER.md` ends at
SCR-0018. SCR-0001 already has a `pins` table and `pinRoot` /
`unpinRoot` commands; SCR-0008 already enqueues them; SCR-0016
already calls "SCR-0015's pin API." Those are callers without a
callee. A new ledger id is the triage rule this repo already
uses; IDs are not self-allocated in the ledger file, but this
review names SCR-0019 so the next triage pass has a single
string to write down.

**Cost if wrong.** If someone would rather extend 0015 from
spike to feature, the work is the same and the id is the
wrong label. If we leave Q9 open, AC9–AC11/AC15 stay vacuously
green (Finding 8) and Keep Offline is a menu item that queues
nothing.

**Spec edit.** Replace Q9 with a decided pointer. Out of scope
already says pinning has no owner — change that to SCR-0019.
AC9's store-equality half, AC10, AC11, AC15 move there. This
spec keeps the FileProviderUI view-model assertion.

### Q10 — `cancelRequest(withError:)` and Finder's own alert

**Decision.** Genuine user cancel uses
`FPUIErrorDomain` / `FPUIExtensionErrorCodeUserCancelled`.
Acknowledge-only sheets (R11) use `completeRequest()`. Do not
call `cancelRequest` with `FPUIExtensionErrorCodeFailed` for a
successful explanation. No device test is required to ship
that split.

**Reasoning.** `FPUIActionExtensionContext.h` 54–58: cancel
"if the action fails"; domain `FPUIErrorDomain`; code an
`FPUIExtensionErrorCode`. `UserCancelled` is the code whose
comment is "the action was canceled by the user." `Failed` is
the one that invites a system error. R11's "nothing failed
here — the user asked and we answered" is the
`completeRequest()` path. The header already answers the
question the spec was going to measure.

**Cost if wrong.** If Finder still draws chrome on
`UserCancelled`, the user sees a second dismiss. Ugly, not
data-losing. If we `completeRequest()` on a real cancel, we
can commit the pin R23 forbids.

**Spec edit.** Add to R23:

> User cancel is `cancelRequest(withError:)` with
> `FPUIErrorDomain` / `FPUIExtensionErrorCodeUserCancelled`.
> An acknowledge-only sheet (R11) calls `completeRequest()`.

Delete Q10.

---

## What this pass does not ask you to reopen

The mock cannot draw a disabled custom action; that is a
framework fact, not a fidelity bug. `TRUEPREDICATE`, the
exception shim in AC2, the no-synthesised-URL rule, the
testing-mode strip, and the macOS 14 floor are all right.
R-g's "quitting the menu bar breaks Copy and Open" is real
under the spec as written and is removed by the Q5 rewrite,
not by living with it.

After the Job 2 edits land, the "blocked on Q1, Q7, Q9"
banner is stale. The remaining work is the SCR-0011 clause
13/16 amendments, the SCR-0005 `fields` / `webViewLink`
column, the SCR-0019 ledger row, and rewriting Keep Offline
as a FileProviderUI-only action. Those are
implementation-blocking. None of them is an open question.
