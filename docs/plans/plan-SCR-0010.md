# plan-SCR-0010 — The right-click menu

**Spec:** `docs/specs/spec-SCR-0010.md` (all ten questions decided — three in its Decisions section, seven
in `docs/reviews/review-SCR-0010.md` §Job 2) · **Surface:** macos · **Pipeline:** native / device-gated
**Mocks:** `finder-context-menu.html`, `finder-preflight-alert.html`
**Depends on:** SCR-0001 (store, merged), SCR-0004 (the extension target and its plist, merged),
SCR-0005 (`ItemMapping`, the field mask, `webViewLink` — building), SCR-0008 (`commands`, the result
surfaces, merged). Delegates to SCR-0007, SCR-0011, SCR-0016, SCR-0017, SCR-0019 — **none of which is
built**, which is the single largest constraint on this plan's shape.

> **SDK verification, 2026-08-15.** Every framework claim below was read from
> `$(xcrun --show-sdk-path)` (`MacOSX26.5.sdk`) `FileProvider.framework/Headers/` and
> `FileProviderUI.framework/Headers/`, not from `docs/deep-research/`. The header agrees with the
> spec on all of: `performAction(identifier:onItemsWithIdentifiers:completionHandler:)`;
> `userInfo` values restricted to String/Number/Bool/Date; `*.inherited` keys surfacing as
> `inheritedUserInfo` / `resolvedUserInfo` on descendants with the nearest ancestor winning;
> the closed `NSFileProviderUserInteractions` `action` set (so clause 24 is right that no plist
> pre-flight can attach to a custom action); `completeRequest` / `cancelRequestWithError:` with
> `FPUIErrorDomain` and `FPUIExtensionErrorCodeUserCancelled`; and
> `NSExtensionContext.openURL:completionHandler:` — inherited by `FPUIActionExtensionContext`,
> which marks only `completeRequestReturningItems:` `NS_UNAVAILABLE`. Three things the header
> adds that the spec does not have are in **Shape**.

## Shape

**The design tension: the menu is decided by a string in a bundle the gate never compiles, and every
way that string can be wrong is silence.** A missing predicate hides the action, a malformed one
hides the action, a key nobody published makes the comparison nil and hides the action, and the wrong
plist nesting hides all seven at once. The logic behind the menu is trivially testable; the artifact
that decides whether any of it is ever reached is not. Everything below is arranged around closing
that gap:

1. **One Swift catalog is the source of truth, and the two `Info.plist`s are checked against it in
   both directions.** `ActionCatalog` holds the seven entries — identifier, name key, rule, receiver.
   AC1 (every action has a rule), AC2 (every rule parses) and AC4 (no orphan declaration, no orphan
   handler) are then three assertions over one list and the committed plists, not two lists that
   drift. This is the `packages/design-tokens` drift-check pattern the repo already runs.
2. **Comparisons are written `== YES` / `!= YES`, never `== NO`.** An unpublished `userInfo` key is
   nil; `nil == NO` is false and `nil != YES` is true. The review's own rewrite of Keep Offline's rule
   uses `!= YES` for exactly this reason, and the spec's R10 prose (`isPinned == NO`) does not. Written
   the spec's way, Keep Offline is absent on every item until the pin engine ships — which looks
   identical to a build problem and is the "costs people days" case R-e names.
3. **Dotted keys are unavoidable, so key syntax is settled before anything else is written.** The
   framework requires the inherited pin key to *end* in `.inherited`, and A5 namespaces everything
   `app.scrim.*`. Whether an `NSPredicate` key path can address a quoted dotted segment
   (`$fileproviderItem.resolvedUserInfo."app.scrim.isPinned.inherited"`) is nowhere in the header or
   the corpus. AC3 answers it off-device on day one. If it cannot, the fallback is a single-segment
   name plus the mandatory suffix (`app_scrim_isPinned.inherited`), which is a rename inside
   `ItemUserInfo` and touches nothing else — which is why that file owns every key string.
4. **Seven actions, three processes, and the split is not a style choice.** The declaring target *is*
   the receiver (header: custom actions are defined in the extension's own `Info.plist`; there is no
   hand-off from `performAction` into `prepare(forAction:)`), so:

   | Receiver | Actions |
   |---|---|
   | File Provider extension — `performAction`, no UI | `freeUpSpace`, `retryFailed`, `copyDriveLink` |
   | FileProviderUI extension — `prepare(forAction:itemIdentifiers:)` | `keepOffline`, `openInDrive`, `exportCopy`, `resolveConflict` |

   Keep Offline is FileProviderUI-only (review Finding 2): it needs a sheet on the Workspace-doc path,
   on the warn path and on the block path, and an identifier declared twice contradicts R5.
5. **Four of the seven callees do not exist, so dispatch is a struct of closures, not a protocol per
   callee.** `ActionHandlers` is injected at each extension's composition root. Declaring
   `EvictionRunning` / `ExportPresenting` / `ConflictResolving` / `TransferRetrying` here would be the
   first of two declarations when SCR-0016, SCR-0011, SCR-0017 and SCR-0007 land, which is the
   two-worktrees-one-type failure this project has already paid for once.

### Three things the header adds that the spec does not have

- **The system already draws its own "Download Now" contextual entry**, suppressible with
  `NSExtensionFileProviderAllowsContextualMenuDownloadEntry=0` in the File Provider extension's
  `Info.plist` (`NSFileProviderItem.h`). Shipping "Keep Offline" beside a system item that
  materializes once and tracks nothing is precisely the false model `DESIGN.md` §"The asymmetry the
  interaction model must express" forbids. **Set it to 0** — and note the cost honestly: once set, we
  own every download affordance in that menu, so a predicate bug leaves the user with no way to
  download at all. That raises the value of AC1–AC3, it does not change them.
- **`performAction` returns `NSProgress`**, and a cancelled progress obliges the extension to call the
  completion handler with `NSUserCancelledError`. R19/AC5 count completions and never exercise that
  path; the plan adds it (Tests, AC5).
- **A fire-and-forget action has no user-visible error channel.** Its only output is an `NSError?` that
  the system may or may not present — undocumented either way. So R9's "fails with a user-visible
  error naming the item" cannot be met from `performAction`. Copy Drive Link takes SCR-0016 clause 9's
  route instead: record an error row through `ExtensionStoring.recordError`, post the store's Darwin
  notification, let SCR-0008/SCR-0018 present it, and complete. If the host is quit the row waits,
  which is honest; the pasteboard is left untouched either way (never cleared — clearing is a
  mutation and AC16 asserts it did not happen).

## Files

**Add — `Sources/AppCore/Actions/`**

| File | Holds |
|---|---|
| `ActionIdentifier.swift` | the seven reverse-DNS identifiers as an enum plus each one's receiver. Exhaustive switching is what makes a declared-but-unhandled action a compile error rather than a menu item that does nothing |
| `ActionCatalog.swift` | the seven entries — identifier, `InfoPlist.strings` name key, rule string, receiver. The only place the set exists |
| `ActivationRule.swift` | `TRUEPREDICATE` or `SUBQUERY(fileproviderItems, $fileproviderItem, <test>).@count > 0`, built from typed tests. The `!= YES` rule from Shape 2 lives here, so no rule can be hand-written the unsafe way |
| `ItemUserInfo.swift` | the seven key strings and the row → `[String: Any]` builder. Booleans only (R-d), `app.scrim.isPinned.inherited` set on pin roots alone (the framework does the descent), the other six per item |
| `ActionHandlers.swift` | the closure table, one entry per identifier, plus the recording double the routing tests drive |
| `KeepOfflineSelection.swift` | splits an identifier set into blob members, Workspace docs and already-covered items, and carries the skipped-doc names R11's sheet reads |
| `PinPreflight.swift` | A3's three constants in one place, and `decide(pinnable:freeSpace:) -> .proceed / .warn / .block` over the byte count, item count and `isExact` flag SCR-0019 R23 returns. Computes no figure itself |
| `DriveLinkAction.swift` | reads the stored `webViewLink`, refuses to synthesise one, returns a URL or a named-item failure. One implementation shared by Copy and Open, so the absent-field rule has one behaviour |
| `PasteboardWriting.swift` | protocol + `GeneralPasteboard` + recorder. The only `NSPasteboard` reference in the feature |
| `ExtensionURLOpening.swift` | protocol + recorder over `extensionContext.open(_:completionHandler:)`. **Not** SCR-0002's `BrowserOpening`: that returns `Void`, and the success flag is exactly what R22's error branch reads |

**Add — `Sources/AppUI/Actions/`:** `PinPreflightView.swift` (the mock's warn and block states, real
figures, confirm button reading "Keep offline"), `WorkspaceDocSheet.swift` (R11's explanation plus the
skipped-doc names), `ActionSheetChrome.swift` (the container the FPUI controller hosts, and the one
place a terminate decision is expressed).

**Add — `Sources/FileProviderUIExtension/ActionViewController.swift`** — the
`FPUIActionExtensionViewController` subclass; switches on `ActionIdentifier`, hosts an AppUI view,
terminates exactly once. Wired as an **SPM target as well as an Xcode target**, the same trick
`FileProviderExtension` uses, so `swift build` type-checks it. If `swift build` cannot resolve
`FileProviderUI` on a bare toolchain, the shell stays Xcode-only and the loss is one file — every
decision it makes already lives in `AppCore`/`AppUI`.

**Add — `Sources/PredicateExceptionShim/`** (`ScrimPredicateShim.h` / `.m`) — AC2's deliverable: an
Objective-C `@try`/`@catch` around `+[NSPredicate predicateWithFormat:]` returning nil on
`NSInvalidArgumentException`. It must be Objective-C; Swift cannot catch an `NSException`, so without
it AC2 either crashes the test process or passes vacuously.

**Add:** `Signing/Info-ExtensionUI.plist` (extension point `com.apple.fileprovider-actionsui`,
principal class, App Group), `Signing/ExtensionUI.entitlements`,
`Signing/ExtensionUI-Debug.entitlements` (the only file carrying testing-mode, per SCR-0004's pattern).

**Change — consumed, not redeclared:**

| File (owner) | Change |
|---|---|
| `Sources/FileProviderExtension/FileProviderExtension.swift` (SCR-0004) | conform to `NSFileProviderCustomAction`; the method body is a switch over `ActionIdentifier` into `ActionHandlers` |
| `Sources/AppCore/Enumeration/ItemMapping.swift` (SCR-0005) | call `ItemUserInfo.build` when constructing every item |
| `Sources/SyncStore/ExtensionStore.swift` (SCR-0001) | `ExtensionStoring` gains `enqueue(_:)`. `SyncStore.writeCommandQueue` is already deliberately un-role-gated ("the one table both roles touch"), so this is a protocol-surface addition, not a role change — see Carried decisions |
| `Signing/Info-Extension.plist` (SCR-0004) | the three fire-and-forget declarations, plus `NSExtensionFileProviderAllowsContextualMenuDownloadEntry` = `0` |
| `project.yml` (SCR-0004/0008) | the `ScrimFileProviderUI` app-extension target, embedded in `Scrim`, sharing the App Group and keychain access group |
| `Package.swift` | `FileProviderUIExtension` and `PredicateExceptionShim` targets; `AppCoreTests` depends on the shim |
| `docs/TESTING.md` | the third-process lane and what it cannot cover |

## Order

1. **`ItemUserInfo` + `ActivationRule` + `ActionCatalog`, with AC1–AC3, before anything else.** Both
   of the failure modes that make this feature invisible are decided here — the nil-key comparison and
   whether a quoted dotted key path resolves at all — and both are answerable off-device in an
   afternoon. Every other file is only reachable through a rule that matched.
2. The Objective-C shim and AC2. It is the only thing standing between AC1–AC3 and a suite that
   crashes or lies.
3. `ActionIdentifier` routing + `ActionHandlers` + the `performAction` switch (AC4, AC5), against
   recording closures.
4. `DriveLinkAction`, `PasteboardWriting`, `ExtensionURLOpening` (AC7, AC8, AC16) — the two actions
   with no unbuilt callee, so they are the first end-to-end paths that can be finished.
5. `KeepOfflineSelection` + `PinPreflight` (AC6, AC9, AC15).
6. The FPUI target, the three AppUI views, the terminate discipline (AC12, AC14).
7. Plists, entitlements, `project.yml`, the Download Now suppression, AC13.

## Tests (`Tests/AppCoreTests/Actions/`, `Tests/AppUITests/Actions/`)

- **AC1 / AC4** — parse both committed `Info.plist`s and assert set-equality with `ActionCatalog` in
  *both* directions, plus a non-empty rule on every entry. The vacuous pass to design out: a parser
  that finds no actions array (wrong nesting, wrong file) reports a clean tree. So the test asserts a
  known-present count per bundle first, and fails if either plist yields zero.
- **AC2** — every rule string through the shim; a caught exception fails. Positive control: a
  deliberately malformed fixture rule must be *caught*, or the shim is not wired and the whole check
  is a no-op that passes on anything.
- **AC3** — table over synthetic `fileproviderItems` dictionaries: cloud-only folder, pinned folder
  (own key), pinned *descendant* (key only in `resolvedUserInfo`), Workspace doc with and without
  `canExport`, conflicted item, item with failed uploads, mixed selection. What must fail while the
  feature is broken: **an item whose dictionary omits the key entirely** — that row is what catches
  the `== NO` trap, and a table containing only fully-populated items passes over the bug.
- **AC5** — counting spy over success, Drive error, unknown identifier, empty identifier set, **and a
  cancelled `NSProgress`**, which must complete with `NSUserCancelledError`. A test that only counts
  the happy path passes while the cancel path never completes and Finder hangs the action.
- **AC5 / R20** — the completion handler returns before any injected HTTP task finishes. Asserted
  against a client double that never completes; a test that merely counts completions cannot see a
  handler held open across a `files.get`.
- **AC6** — Keep Offline on a Workspace-only selection: zero `fetchContents`, zero enqueued commands,
  terminates in `completeRequest()`, and the sheet names the skipped doc. Assert the sheet's model
  carries the filename — a test asserting only "no download happened" passes against a handler that
  does nothing at all.
- **AC7 / AC16** — Copy Drive Link puts the exact stored `webViewLink` on the recording pasteboard,
  read from the store inside the assertion. With the field absent: zero pasteboard writes *and* one
  recorded error row naming the item. Asserting only "the pasteboard was not written" passes against a
  handler that silently does nothing on every item.
- **AC8** — Open in Google Drive issues exactly one `open` carrying that URL, zero `fetchContents` and
  zero Drive API calls; `success == false` yields the error view and still exactly one terminate.
- **AC9 / AC15** — `PinPreflight.decide` over three fixtures: a single folder above the warn
  threshold; a 3,000-item selection of individually small items where **no item carries
  `needsPinPreflight`** (R26 — this is the row that fails while the per-item flag is treated as the
  gate); and an `isExact == false` floor already over the block threshold, which must block.
- **AC12** — the File Provider extension's `performAction` is never entered for the four FPUI
  identifiers (counting spy), and those four appear only in the FPUI plist (AC1's parser). The third
  check — the process list and a linked-framework check — is device work and is on the checklist, not
  faked here.
- **AC14** — every FPUI path terminates exactly once: success `completeRequest()`, user cancel
  `cancelRequest(withError:)` with `FPUIErrorDomain` / `FPUIExtensionErrorCodeUserCancelled`, error
  path once. And a cancelled path enqueued zero commands — asserted **alongside a confirmed path in the
  same test that did enqueue one**, per SCR-0019's rule, so "unchanged" cannot pass against a feature
  that never writes anything.
- **AC13** — the release entitlements parser already shipped for SCR-0004 extended to the third
  bundle: two positive keys present, testing-mode absent, and a file that failed to parse fails.
- **R25 copy** — `PinPreflightView` renders both real figures, states resume across sleep *and*
  restart, and its confirm button reads "Keep offline". A substring lint, with the `design-review`
  pass owning whether it reads as a pair with Free Up Space.

## Boundaries stubbed, and why

| Boundary | Seam | Stays unverified until a device |
|---|---|---|
| Whether the actions array is nested correctly and Finder shows anything at all | — | first signed run: wrong nesting hides all seven silently, and no off-device test can see it |
| `NSPasteboard.general` from the `fileproviderd` sandbox (Q5's un-cited arm) | `PasteboardWriting` | a signed build; if denied, Copy fails closed and SCR-0008 owns the request row |
| `extensionContext.open(_:)` actually launching a browser from a view service | `ExtensionURLOpening` | a signed build; the header does not mark it unavailable, which is not the same as it working |
| The system instantiating `FPUIActionExtensionViewController` at all | — | a registered domain; the sheet can be previewed in `AppUI` but not its invocation |
| Whether declaration order groups or separates items (Q6 — decided as "it does not") | — | not verified at all; R18 has already reduced to naming and copy |
| Pin figures, eviction runs, export sheet contents, conflict UI, retry execution | `ActionHandlers` closures | SCR-0019 / SCR-0016 / SCR-0011 / SCR-0017 / SCR-0007 ship |

## Manual checklist (device, signed Debug build, testing-mode entitlement)

- All seven actions appear on the right specimens, and **no system "Download Now" item appears**
  beside Keep Offline once the suppression key is set.
- Keep Offline on a Google Doc draws R11's sheet and leaves the file cloud-only.
- Copy Drive Link puts the link on the real pasteboard (AC7's device half); Open in Google Drive opens
  the browser with the host app quit (R-g's whole point).
- AC12's third check: an `FPUIActionExtension` process exists for the request, and the File Provider
  extension binary links no AppKit window entry point.
- `codesign -d --entitlements - --xml` on the FPUI Release binary; a read yielding no entitlements
  fails rather than passes.

## Carried decisions

**The spec's R21, R22 and AC16 are stale text.** They describe an extension→host channel; the review's
Q5 and Q7 removed it, and the spec's own Decisions section ("No new channel") follows the review. Build
to Q5: Copy Drive Link in `performAction` writing `NSPasteboard.general` directly, Open in Google Drive
in FileProviderUI calling `extensionContext.open`. Neither action launches or requires the menu-bar
host. Apply the Q5 replacement text to R21/R22/AC16 in the same change.

**AC9 carries a dead fragment** — a "(b) plist route" branch asserting substitution values passed to an
alert configuration. Clause 24 and review Finding 3 established that no such alert exists for a custom
action, and the header confirms it. There is one route; assert the view model.

**R13's callee, and the one store change this feature needs.** `HostStoring.enqueue` is not reachable
from the extension role — `ExtensionStoring` exposes only `acknowledgeCommand`. But
`SyncStore.writeCommandQueue` is deliberately un-role-gated, so adding `enqueue(_:)` to
`ExtensionStoring` is a protocol-surface change SCR-0001 owns, and it keeps Retry on the one path
SCR-0007 executes rather than growing a second retry implementation inside a menu handler. **If
SCR-0001 declines it**, the fallback is declaring `retryFailed` in the FileProviderUI extension, which
holds a host-role handle (SCR-0019 clause 3) — that costs a sheet the spec did not ask for and is the
worse option, not an equal one.

**Prerequisites, in plan-SCR-0004's spirit — apply them first if unapplied:** SCR-0005 persists
`webViewLink` and `resourceKey` and requests them in its field mask (review Q8); SCR-0011 clause 13
lets a pure-Workspace selection match and narrows its `"offline"` lint to the explanation rather than
the action name (Finding 1); SCR-0011 clause 16 moves to `app.scrim.canExport` and to FileProviderUI
(Finding 4); SCR-0001 clarifies that the FPUI extension is a host-role store client (SCR-0019 clause
3). Each is a contradiction between shipped specs, and building over one produces code that satisfies
this spec and violates another.

A3's thresholds ship as decided — warn at ≥5 GB or ≥2,000 items, block below 10 GB free — as three
constants in `PinPreflight`, shared with SCR-0019 A5 rather than copied.
