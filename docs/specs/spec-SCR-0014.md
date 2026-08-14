# spec-SCR-0014 — When Finder looks wrong

**Status:** In review — implemented on `scr-0014-diagnostics` · **Surface:** macos · **Priority:** P2 · **Pipeline:** native / device-gated
**Brief:** `docs/features-to-triage/consumed/SCR-diagnostics-and-rebuild.md`
**Mocks:** `design/mocks/html/settings-advanced.html` (primary), `design/mocks/html/menubar-diagnostics.html`

## Summary

Two user-invoked recovery affordances for a Finder location that is visibly wrong when the user has
no way to say why, plus one launch-time sweep. **Collect a report** assembles a Scrim-authored
diagnostics bundle the user saves to disk and attaches to an email — nothing is transmitted.
**Rebuild this location** removes and re-adds the File Provider domain while preserving downloaded
content. Third, at launch Scrim lists any of *its own* domains that no longer have an account row
behind them and offers a Remove (R23) — not a repair the user reaches for, but residue it would
otherwise never see. An auto-expiring verbose-logging toggle feeds the first.

Rebuild is a composition, not a documented procedure, and the spec should not claim otherwise.
Apple documents `reimportItems(below:)` as the non-destructive repair for an extension that "has
lost track of its synchronisation state" (`NSFileProviderManager.h:405-444`), and documents
remove-and-re-add for the case where the extension "is not interested in preserving the data cached
on disk" (`:420-421`). Preserving the data across a remove-and-re-add — `removeDomain(mode:)`'s
`preservedLocation` fed to `importDomain(fromDirectoryAtURL:)` — is ours to justify: `importDomain`
is documented for data "previously managed without a file provider" (`:375-376`), not for a
directory that a File Provider domain just relinquished. See the first open question.

The brief assumed `requestDiagnosticCollection` produces our attachable file. The SDK says otherwise
(`NSFileProviderManager.h:635-663`): it prompts the user, sends to **Apple**, returns nothing to us,
and is macOS 15.4+. It is therefore a secondary, optional "also report this to Apple" action, not
the diagnostics mechanism.

## Context & evidence

- `docs/deep-research/claude-local.md` §6.1 names `requestDiagnosticCollection(for:errorReason:completionHandler:)`
  and Apple's downloadable File Provider logging `.mobileconfig` profile as the two things worth
  wiring into a Report a Problem flow; its §1 table records that "`DomainRemovalMode` controls
  whether local files survive".
- `docs/deep-research/perplexity.md` §2 (eviction/purgeable subsection): macOS upgrades produce
  "ghost File Provider extensions from apps that were uninstalled long ago", requiring "removal of
  old domain entries", and suggests "possibly offering a 'reset integration' option that removes
  and readds domains to clear erroneous state". **Both halves are about other applications'
  leftovers and both are the author's suggestion, not documented Apple practice** — this feature
  neither detects nor repairs another provider's domains (see Out of scope), so perplexity §2 is
  motivation for Rebuild existing at all, and is not evidence that Rebuild is the sanctioned repair
  for a ghost domain. Its §1 records that `DomainRemovalMode` lets macOS callers "retain
  already downloaded files or those with unsynchronized local changes";
  `docs/deep-research/gemini.md` §"…DomainRemovalMode" recommends `.preserveDirtyUserData` as the
  preservation mode, so that "files containing local, unsynced modifications are retained rather
  than destructively purged" — see R18 for why this feature uses mode 2 instead.
- **SDK verification** (`MacOSX26.5.sdk/…/FileProvider.framework/Headers/`, read 2026-08-15):
  - `NSFileProviderManager.h:20-31` — `RemoveAll`=0, `PreserveDirtyUserData`=1 ("keeps the at least
    all the dirty corresponding user data around"), `PreserveDownloadedUserData`=2 ("keeps all the
    downloaded corresponding user data around"). macOS 12.0+. **The header describes two different
    sets and no containment between them**; `spec-SCR-0004.md` clause 14 relies on exactly that,
    using mode 1 to drop downloaded copies while keeping dirty ones.
  - `:239` — `removeDomain:mode:completionHandler:` returns `(NSURL *_Nullable preservedLocation,
    NSError *)`. **Preserved data is relocated, not left in place**; re-adding does not reattach it.
    The URL exists only once that completion handler runs, which bounds what R21 can persist ahead
    of the call.
  - `:373-402` — `importDomain:fromDirectoryAtURL:` "request[s] the creation of a new domain that
    will take ownership of on-disk data that were **previously managed without a file provider**"
    (`:375-376`) — i.e. its documented use is migration into File Provider, not re-adoption of a
    directory a domain just released. It takes ownership of an on-disk directory, which
    "will be moved away"; the extension receives `createItemBasedOnTemplate` with
    `NSFileProviderCreateItemMayAlreadyExist` (`NSFileProviderReplicatedExtension.h:57`) per item
    and `importDidFinishWithCompletionHandler:` (`:895`) at the end. Fails
    `NSFileWriteFileExistsError` if the domain exists, `NSFeatureUnsupportedError` if the system
    disallows migration. `:229` — `addDomain:` fails `NSFileWriteFileExistsError` if the
    replication location already exists on disk.
  - `:441` — `reimportItems(below:)`, macOS 11+: the non-destructive repair for an extension that
    "has lost track of its synchronisation state". The same doc comment reserves remove-and-re-add
    for the other case — "in case the extension has lost its synchronisation state **and is not
    interested in preserving the data cached on disk**, it can remove and re-add the affected
    domain" (`:420-421`) — and warns that a reimport on the root item "will cause the system to
    rebuild its backing store for the domain" and may stop the extension process (`:427-431`).
    `:532` — `waitForStabilization`. `:543-548` —
    `disconnect(reason:options:)` / `reconnect()`, with `DisconnectionOptionsTemporary` documented
    for "during e.g. an update".
  - `:635-663` — `requestDiagnosticCollection`: "**ask their permission to collection diagnostic
    information and to send them to Apple**"; "global throttling on it preventing spamming the
    users"; "will return whether the call was allowed or not - not if it suceed"; "will only return
    an error if the user was not on a Seed build"; intended "in collaboration with Apple … when you
    detect a misbehavior … likely caused by a system bug". Availability macro
    `FILEPROVIDER_API_AVAILABILITY_FEEDBACK` = **macOS 15.4+** (`NSFileProviderDefines.h:50`),
    above this project's macOS 14 floor.
  - `OSLog.framework/Headers/Store.h:26-88` — `OSLogStore.local()`: "Gaining access to the local
    unified logging system requires permission from the system. The caller must be run by an admin
    account." `.system` scope = "the entire system; i.e., all logs" (macOS 12+);
    `.currentProcessIdentifier` returns only the calling process, excluding both the extension and
    `fileproviderd`.
- `DESIGN.md` — copy is about Drive and this Mac, not our sync engine; buttons say the outcome;
  three of the four failure classes are not faults; never imply that quitting the menu bar app
  stops sync.
- `docs/CODING_PRACTICES.md` §4 Logging (A09) — "Never log values that are (or transitively
  contain) … tokens, secrets, API keys, JWTs, or full env/config objects", and "Configure
  Pino/Winston with a `redact` allowlist (`password`, `token`, `authorization`, `cookie`,
  `*.passwordHash`)". That second line names a *path list* handed to a logger — a mechanism that
  redacts the paths it is given and passes everything else through, which is the opposite of the
  default-exclude R8 requires. CP §4 is therefore the prohibition this feature inherits, not the
  mechanism it implements; R8 states the mechanism itself. §"No invented APIs" (agent protocol 6).

## Requirements

**Diagnostics bundle**

- **R1.** Settings → Advanced exposes **Collect a report…**: assembles a Scrim-authored bundle,
  presents an `NSSavePanel`, writes one `.zip` named `Scrim-diagnostics-<yyyyMMdd-HHmmss>.zip`, and
  writes nothing outside the chosen location.
- **R2.** Collection performs **no network request**; nothing is uploaded and no copy is retained
  after the save panel completes.
- **R3.** The bundle contains at minimum: app + extension version/build; macOS version; each
  registered domain's `identifier`, `displayName`, `isDisconnected`, `userEnabled`, `hidden`,
  `replicated` and whether an account row backs it; the six sync-status checklist rows from
  `menubar-diagnostics.html`; counts (items enumerated, pinned roots, pending items, errored items
  by `NSFileProviderError` code); the last 24 h of Scrim's own OSLog entries from both subsystems;
  and a `manifest.json` listing every included file with its byte size.
- **R4.** The bundle attempts system File Provider log entries via `OSLogStore(scope: .system)`. When
  that throws — the documented non-admin case (Store.h:71) — it includes
  `system-logs-unavailable.txt` naming the reason and the command the user can run, and collection
  still succeeds. Missing system logs are never a collection failure.
- **R5.** No OAuth access token, refresh token, `Authorization` value, client secret, PKCE verifier
  or Keychain item value appears anywhere in the bundle, in any file, at any nesting depth.
- **R6.** No file content appears: no file bytes, no exported Google Docs conversions, no thumbnails,
  no QuickLook previews.
- **R7.** File and folder names are replaced by `name-<hex>`, `<hex>` = first 8 bytes of
  `SHA-256(salt ‖ name)`, `salt` = 32 random bytes generated per bundle and never written into it —
  so occurrences of one name match within a bundle and not across bundles. Drive `fileId`s stay
  unredacted; they are opaque and needed to correlate with Drive.
- **R8.** Structured fields reaching the bundle are default-excluded: a key/value pair is copied into
  the bundle only if its key is on an explicit allowlist, so a newly added log field or domain
  property is absent until someone adds it. This covers fields and **not** free-text: a token
  interpolated into a log line's message string is a value, not a field, and passes an allowlist
  untouched. Message strings are therefore additionally scanned before inclusion, and any line
  matching the token shapes R5 names (`ya29.`-prefixed and `1//`-prefixed Google tokens, `Bearer `
  followed by a non-space run, and any base64url run of ≥ 40 characters) is dropped whole rather
  than partially masked. R5 is the standing prohibition; this clause and AC3–AC4 are how it is held.
- **R9.** The menu bar popover's **Copy diagnostics** copies a plain-text summary — the six checklist
  rows with state and metadata — to the pasteboard, subject to R5–R7. It is lighter than R1, not a
  substitute for it.

**Reporting to Apple (secondary)**

- **R10.** On macOS 15.4+ the report flow offers a separate, unchecked **Also send a report to
  Apple** control calling `requestDiagnosticCollection(for:errorReason:completionHandler:)` with the
  reported item's identifier, or `.rootContainer` when there is none, and an `NSError` describing the
  symptom. Below 15.4 the control is absent.
- **R11.** Its copy states that macOS asks permission, that the report goes to Apple and not to
  Scrim, and that macOS may decline. A non-error completion is reported as "macOS accepted the
  request", never "a report was sent" — per the header, success means the call was allowed, not that
  collection occurred.
- **R12.** R10 never gates R1. A failure, throttle or decline leaves the saved bundle unaffected and
  raises no error alert.

**Verbose logging**

- **R13.** Settings → Advanced exposes a **Verbose sync logging** toggle, off by default; its state
  and expiry timestamp live in the shared store so app and extension read one value.
- **R14.** Enabling sets expiry to now + 24 h. Both processes treat verbose logging as off once
  expiry has passed — checked at launch and on each state read — and the toggle then renders off, so
  no timer needs to survive a restart.
- **R15.** The toggle's hint states that it slows sync, and the UI shows remaining time while on.

**Rebuild this location**

- **R16.** Settings → Advanced exposes **Rebuild this location…**, per account. It runs, in order:
  (a) preflight (R17); (b) write a rebuild-in-progress marker to the shared store naming the domain
  identifier and the account, **before any call that can relocate data**, and flush it; (c)
  `disconnect(reason:options: .temporary)`; (d) `waitForStabilization`; (e)
  `removeDomain(domain, mode: .preserveDownloadedUserData)`; (f) persist the returned
  `preservedLocation` onto the existing marker before any further step; (g) confirm via
  `getDomains` that the domain is gone; (h) `importDomain(newDomain, fromDirectoryAtURL:
  preservedLocation)`; (i) on `importDidFinish`, clear the marker and `reconnect()`. The marker in
  (b) is what makes an interruption *during* (e) recoverable: `preservedLocation` does not exist
  until `removeDomain`'s completion handler runs (`NSFileProviderManager.h:239`), so no design can
  persist the URL ahead of the removal, and a marker without a URL is the only signal available for
  that window.
- **R17.** Rebuild is refused, with a named reason and no state change, when any of the following
  hold: an upload or download is in flight; the pending set is non-empty; any item carries unsynced
  local modifications; or the account is signed out. The refusal names which condition fired and how
  many items it covers.
- **R18.** `.preserveDownloadedUserData` (mode 2) is used rather than `.preserveDirtyUserData`
  (mode 1). The two modes preserve different sets and neither contains the other — mode 1 keeps
  dirty items and lets clean downloads go, mode 2 keeps downloaded items and says nothing about a
  dataless item carrying an unsynced rename or delete. Mode 2 is correct **here** only because
  R17 refuses the rebuild while any item is dirty or pending, so the set mode 1 exists to rescue is
  empty at the moment (e) runs, and the set that matters — every downloaded byte the user would
  otherwise redownload — is exactly mode 2's. If R17's preflight is ever relaxed, this choice has
  to be revisited, and `gemini.md`'s `.preserveDirtyUserData` recommendation becomes the right one.
  `.removeAll` is never used by this feature.
- **R19.** Every file that was downloaded before a rebuild is downloaded after it, at the same path,
  with the same content. Pinned/offline roots are unchanged: the pin set is Scrim's own state keyed
  by Drive `fileId` and is not touched by domain removal.
- **R20.** If step (h) fails with `NSFeatureUnsupportedError` or any other error, Scrim calls
  `addDomain` for the new domain and surfaces the preserved directory to the user by name and path,
  with a Reveal in Finder action. Preserved content is never deleted by Scrim.
- **R21.** If the process is interrupted anywhere between (b) and (i), the marker is found on next
  launch and the user is offered resumption or reveal. Two cases: with a `preservedLocation` on the
  marker, the offer names the directory and can resume at (g). Without one — the crash landed inside
  (e), so the URL was never returned — Scrim reports that a rebuild was interrupted, names the
  account and domain, and offers a Reveal that opens the parent directory macOS relocates preserved
  data into rather than a specific path it cannot know. Neither case silently abandons a stranded
  preserved directory, and neither case starts a fresh rebuild without the user asking.
- **R22.** The extension handles `NSFileProviderCreateItemMayAlreadyExist` on
  `createItemBasedOnTemplate` by returning the existing item's identifier for a match rather than
  creating a duplicate in Drive, and implements `importDidFinishWithCompletionHandler:`.
- **R23.** On launch, Scrim lists its own domains via `getDomains`. Any domain whose identifier has
  no live account row in the shared store is presented as a stale location with a Remove action
  using `.preserveDownloadedUserData`. Domains belonging to other providers are neither listed nor
  touched.
- **R24.** All copy on these surfaces follows `DESIGN.md`: buttons name outcomes ("Rebuild this
  location…", "Collect a report…", "Reveal preserved files"), never "OK"; the rebuild sheet says
  what macOS does and what it means for the user's files; no copy implies that quitting the menu bar
  app stops sync.

## Acceptance criteria

1. Collect a report on a domain with ≥1 synced item writes exactly one `.zip` containing
   `manifest.json` to the chosen path, and writes no other file that survives the save panel: a
   filesystem snapshot of the app's container, the temporary directory and the chosen directory,
   diffed across the collection, shows the saved `.zip` and nothing else added. (R1)
2. The collection routine, run with a `URLProtocol` stub registered that records every request the
   process issues and fails it, completes successfully and records zero requests. This asserts the
   collection code path itself, because a live domain's extension, `fileproviderd` and token
   refresh emit traffic of their own that no whole-machine capture can attribute. (R2)
3. With a known refresh and access token in the Keychain, a recursive byte search over every
   extracted file for either literal returns zero matches. (R5)
4. A synthetic log line carrying a token inside its message string — not as a field — is present in
   the source log store and absent from every extracted file. (R8)
5. With a materialized file named `Q3-forecast.xlsx`, a recursive search for `Q3-forecast` and for
   the content's first 32 bytes both return zero matches, and ≥1 entry matches
   `name-[0-9a-f]{16}`. (R6, R7)
6. Two consecutive collections of an unchanged domain produce different `name-<hex>` for the same
   file. (R7)
7. As a non-admin account, collection succeeds and the bundle contains
   `system-logs-unavailable.txt`; as an admin, it contains ≥1 log entry whose subsystem is not
   Scrim's. (R4)
8. On macOS 14 the Also-send-to-Apple control is absent from the view hierarchy; on 15.4+ it is
   present and unchecked. (R10)
9. On macOS 15.4+, with the Also-send-to-Apple control **checked** and
   `requestDiagnosticCollection` stubbed to complete with an error, the stub records exactly one
   call, the saved bundle is byte-identical to the same collection run with the control unchecked,
   and no alert is raised. (R12)
10. Enabling verbose logging, advancing the store clock past expiry, and relaunching both processes:
    the toggle reads off and the extension emits no verbose entries. (R13, R14)
11. With a download in flight, Rebuild returns a refusal naming the condition and item count,
    `getDomains` still returns the original domain, and no `removeDomain` call is made. (R17)
12. On an idle domain of 200 materialized files across 20 folders with 3 pinned roots, Rebuild
    completes; every file is materialized at its original path with an unchanged SHA-256 and the
    pinned-root set is identical. (R16, R19)
13. Injecting `NSFeatureUnsupportedError` at `importDomain`: the domain is re-added, the preserved
    directory retains all 200 files, and the UI shows its path with a working Reveal. (R20)
14. Killing the app between `removeDomain` and `importDomain`, then relaunching: the recovery prompt
    appears and names the preserved location. Separately, killing the app after the (b) marker is
    written but before `removeDomain`'s completion handler runs: the prompt still appears, names the
    account and domain, and offers the no-URL reveal rather than nothing. (R16, R21)
15. A domain whose identifier has no account row is listed as stale on launch; a domain registered
    by a different provider is not listed. (R23)

## Delivery notes (2026-08-15, implementation)

Written by the build, kept to what a later reader cannot recover from the code.

- **The load-bearing open question is answered: `reimportItems(below: .rootContainer)` runs
  first.** `LocationRebuild.rebuild` attempts the documented non-destructive repair, waits for
  stabilization, and escalates to the remove-and-re-add composition **only** when a probe reports
  the condition still present. The ordering is asserted as an index comparison over the recorded
  call log, not as two `contains` checks — "both calls happened" is satisfied by the wrong order.
  The probe (`RebuildConditionProbing`) is a seam: real inconsistent domain state cannot be
  manufactured under `swift test`, so what is tested is that the answer is consulted and that a
  negative stops the sequence before anything is relocated.
- **Verbose logging and the rebuild marker live as files in the App Group directory, not in the
  shared store's schema.** R13 and R16(b) both say "the shared store", and the property that
  matters — both processes read one value — is satisfied by the directory. Adding a settings table
  would be a migration into SCR-0001's schema, with its audit and migration tests, to hold two
  scalars no query joins against. The marker write is `write(.atomic)` **plus** `synchronize()`:
  an atomic rename makes the file appear whole, not appear at all if power is lost a moment later,
  and surviving exactly that moment is the marker's entire purpose.
- **`DomainManaging` gained four members** (`reimportItemsBelowRoot`, `waitForStabilization`,
  `disconnectTemporarily`, `importDomain`) rather than a second seam over the same framework
  object. `disconnectTemporarily` is separate from SCR-0004's `disconnect` on purpose: the two
  disconnections mean different things to the system, and a shared method with an options
  parameter is one wrong argument away from making a log-out temporary.
- **`DomainSnapshot` gained `hidden` and `replicated`**, which R3 requires and which existed
  nowhere. Both have defaults, so no SCR-0004 call site changed.
- **`importDomain` has no async variant in the shipping SDK.** `importDomain(_:fromDirectoryAtURL:
  completionHandler:)` is the imported name and takes a completion handler;
  `NSFileProviderManager.import(_:fromDirectoryAt:)` is the async one, verified by typechecking a
  probe against the SDK rather than by reading the header.
- **The zip is `NSFileCoordinator`'s `.forUploading` read**, which is how the system zips a
  directory. No compression code ships with this feature.
- **AC7's admin half and R22's duplicate-matching arm are parked, not dropped**, each as a
  committed skipped test naming its reason (`Tests/AppCoreTests/Diagnostics/`). R22's carries
  forward to whichever of SCR-0005/0006/0007 implements `createItem`; `importDidFinish` itself is
  implemented, because step (i) waits on it.
- **A3 and A8 were mock changes, made here.** `menubar-diagnostics.html` said "Reset this
  location…" and now says "Rebuild"; `settings-advanced.html` had no stale-location list and now
  has one. A copy test reads both mocks and fails if either regresses.

## Out of scope

- Any transmission of the bundle — no upload endpoint, no email send, no crash reporter integration.
- Distributing or installing Apple's File Provider logging `.mobileconfig` profile; the bundle may
  reference it in text only.
- Detecting or repairing other applications' File Provider domains.
- The sync-status checklist itself and the four failure classes it renders (SCR-0018), the pending/
  transfer state it reads (SCR-0008), and the pin set (SCR-0015/0016) — this feature consumes them.
- Per-item "report this file" entry points in the Finder context menu (SCR-0010).
- Uninstall-time domain cleanup.

## Assumptions

- **A1.** The bundle is capped at 25 MB; log inclusion is truncated oldest-first to fit, and the
  truncation is recorded in `manifest.json`.
- **A2.** Verbose logging expires after 24 h (R14). Chosen because a reproduction session is a
  single sitting and the brief flags the sync cost as measurable.
- **A3.** The label is **"Rebuild this location…"** everywhere. `menubar-diagnostics.html` currently
  says "Reset this location…"; the mock is the outdated one and follows the spec.
- **A4.** The menu bar's Copy diagnostics (R9) copies text only, not a file, matching the mock's
  placement of the heavier action in Settings.
- **A5.** Drive `fileId` values are not secrets and stay unredacted, since a bundle without them
  cannot be correlated against Drive during support.
- **A6.** Rebuild operates on one account's domain at a time; there is no "rebuild all".
- **A7.** The target floor stays macOS 14, so `requestDiagnosticCollection` is availability-gated
  rather than the target being raised for it.
- **A8.** R23's stale-location list has no mock. `settings-advanced.html` shows two buttons and the
  verbose toggle and nothing else, so the launch-time list and its Remove action are spec-only and
  need adding to that mock before implementation — the same status as A3's label divergence. R23 is
  kept rather than cut because a domain Scrim registered and no longer has an account row for is
  Scrim's own residue, distinct from the other applications' ghost domains and the uninstall-time
  cleanup that Out of scope excludes.

## Open questions

- Should **Rebuild** first attempt the non-destructive `reimportItems(below: .rootContainer)`
  (`NSFileProviderManager.h:441`, macOS 11+) and only escalate to remove-and-re-add if the symptom
  persists? This is now the load-bearing question, not a refinement: `reimportItems` is the path
  Apple documents for lost sync state, it relocates nothing, and it rebuilds the domain's backing
  store on a root-item call (`:427-431`) — while remove-and-re-add is documented for the case where
  the data is *not* being preserved (`:420-421`) and `importDomain` is documented for directories
  that were never file-provider-managed (`:375-376`). Against it: a second stage, a "did it work?"
  judgement the user has to make, and the header's warning that a root reimport may stop the
  extension process without calling the completion handler.
- Is 24 h the right verbose-logging expiry, or should it be tied to app quit / a fixed number of
  sync cycles?
- Should `.zip` filenames inside the bundle be hashed too, or is hashing the names *inside* log
  lines and metadata sufficient? (R7 currently covers both; the stricter reading costs legibility
  during support.)
- Does `requestDiagnosticCollection` do anything observable at all on a non-Seed build? The header
  says it only returns an error on non-Seed builds, which reads as "silently accepted and
  discarded". If it is inert outside Apple seeds, R10–R12 become dead UI and should be cut.

## Risks

- **Data relocation on rebuild.** `removeDomain(mode:)` hands back a `preservedLocation` outside the
  domain; a crash between removal and import strands the user's downloaded files somewhere they
  will not think to look. The URL cannot be written ahead of the call that produces it, so the
  window where a crash leaves relocated data and no recorded URL is irreducible — R16(b)'s marker
  narrows it to "we know a rebuild was in flight on this domain" rather than closing it, and R21's
  no-URL branch is what the user gets in that window. It remains the highest-severity path in the
  feature.
- **`importDomain` re-import cost.** Every preserved item produces a `createItemBasedOnTemplate` call
  with `MayAlreadyExist`. On a large domain this is a long, opaque operation; if R22's matching logic
  is wrong it creates duplicates *in Drive*, not just locally.
- **The diagnostics promise is only as good as the redaction allowlist.** R8's field allowlist makes
  new fields excluded by default, but field allowlisting cannot see inside a message string, so a
  log line that interpolates a token into its text is caught only by R8's message scan — a pattern
  match, which is a weaker instrument than a key check and will miss a token shape nobody listed.
  AC3 and AC4 are the real gate and must run on every build.
- **System logs will usually be missing.** `OSLogStore.local()` requires an admin account
  (Store.h:71); on a managed or standard-user Mac the bundle carries Scrim's logs only, which is
  the case where support most needs `fileproviderd`'s side.
- **`requestDiagnosticCollection` may be effectively inert** outside Apple Seed builds and is
  globally throttled regardless — shipping it as a visible control risks a button that reliably
  appears to do nothing.
- **Rebuild will be reached for as a generic fix.** Because it is the only destructive-looking
  button in the app, users will use it for problems it cannot solve (rate limiting, eviction,
  offline — three of the four failure classes are not faults per `DESIGN.md`). The preflight must
  name the actual condition rather than proceeding.
