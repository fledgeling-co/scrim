# spec-SCR-0014 — When Finder looks wrong

**Status:** Triaged · **Surface:** macos · **Priority:** P2 · **Pipeline:** native / device-gated
**Brief:** `docs/features-to-triage/SCR-diagnostics-and-rebuild.md`
**Mocks:** `design/mocks/html/settings-advanced.html` (primary), `design/mocks/html/menubar-diagnostics.html`

## Summary

Two recovery affordances for the case where the Finder location is visibly wrong and the user
has no way to say why. **Collect a report** assembles a Scrim-authored diagnostics bundle the
user saves to disk and attaches to an email — nothing is transmitted. **Rebuild this location**
removes and re-adds the File Provider domain while preserving downloaded content, which is the
documented repair for stale/ghost domains left by an uninstalled app or an OS upgrade. A
verbose-logging toggle that auto-expires feeds the first.

The brief assumed `requestDiagnosticCollection` produces our attachable file. The SDK says
otherwise (§R2, §R3): it prompts the user, sends to **Apple**, and returns nothing to us. It is
therefore a secondary, optional "also report this to Apple" action, not the diagnostics
mechanism.

## Context & evidence

- `docs/deep-research/claude-local.md` §6.1 names `requestDiagnosticCollection(for:errorReason:completionHandler:)`
  and Apple's downloadable File Provider logging `.mobileconfig` profile as the two things worth
  wiring into a Report a Problem flow.
- `docs/deep-research/perplexity.md` §2 (eviction/purgeable subsection): macOS upgrades and File
  Provider behaviour produce "ghost File Provider extensions from apps that were uninstalled long
  ago", requiring "removal of old domain entries", and recommends "a 'reset integration' option
  that removes and readds domains to clear erroneous state". Same report §1 records that
  `NSFileProviderManager.DomainRemovalMode` lets macOS callers "retain already downloaded files or
  those with unsynchronized local changes"; `docs/deep-research/gemini.md` cites `.preserveDirtyUserData`
  for the same purpose. `docs/deep-research/claude-local.md` §1 table: "`DomainRemovalMode` controls
  whether local files survive".
- **SDK verification** (`MacOSX26.5.sdk/…/FileProvider.framework/Headers/`, read 2026-08-15):
  - `NSFileProviderManager.h:20-31` — `RemoveAll`=0, `PreserveDirtyUserData`=1 ("keeps the at least
    all the dirty corresponding user data around"), `PreserveDownloadedUserData`=2 ("keeps all the
    downloaded corresponding user data around"). macOS 12.0+.
  - `:239` — `removeDomain:mode:completionHandler:` returns `(NSURL *_Nullable preservedLocation,
    NSError *)`. **Preserved data is relocated, not left in place**; re-adding does not reattach it.
  - `:373-402` — `importDomain:fromDirectoryAtURL:` takes ownership of an on-disk directory, which
    "will be moved away"; the extension receives `createItemBasedOnTemplate` with
    `NSFileProviderCreateItemMayAlreadyExist` (`NSFileProviderReplicatedExtension.h:57`) per item
    and `importDidFinishWithCompletionHandler:` (`:895`) at the end. Fails
    `NSFileWriteFileExistsError` if the domain exists, `NSFeatureUnsupportedError` if the system
    disallows migration. `:229` — `addDomain:` fails `NSFileWriteFileExistsError` if the
    replication location already exists on disk.
  - `:441` — `reimportItems(below:)`, macOS 11+: the non-destructive repair for an extension that
    "has lost track of its synchronisation state". `:532` — `waitForStabilization`. `:543-548` —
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
- `docs/CODING_PRACTICES.md` §4 Logging (A09) — never log tokens, secrets, headers, or entities
  that transitively carry them; redact by allowlist. §"No invented APIs" (agent protocol 6).

## Requirements

**Diagnostics bundle**

- **R1.** Settings → Advanced exposes **Collect a report…**. It assembles a Scrim-authored bundle,
  presents an `NSSavePanel`, and writes a single `.zip` named
  `Scrim-diagnostics-<yyyyMMdd-HHmmss>.zip`. No file is written outside the user-chosen location.
- **R2.** Collection performs **no network request**. The bundle is never uploaded, and no copy is
  retained after the save panel completes.
- **R3.** The bundle contains, at minimum: Scrim app + extension version and build; macOS version;
  every registered domain's `identifier`, `displayName`, `isDisconnected`, `userEnabled`, `hidden`,
  `replicated`, and whether an account row backs it; the last sync-status checklist state (the six
  rows in `menubar-diagnostics.html`); counts (items enumerated, pinned roots, pending items,
  errored items by `NSFileProviderError` code); the last 24 h of Scrim's own OSLog entries from the
  app and extension subsystems; and a `manifest.json` listing every included file with its byte size.
- **R4.** The bundle attempts to include the system's File Provider log entries via
  `OSLogStore(scope: .system)`. When that throws — the documented case for a non-admin account
  (Store.h:71) — the bundle includes `system-logs-unavailable.txt` stating the reason and the
  command a user can run themselves, and collection still succeeds. Absence of system logs is never
  a collection failure.
- **R5.** No OAuth access token, refresh token, `Authorization` header value, client secret, PKCE
  verifier, or Keychain item value appears anywhere in the bundle, in any file, at any nesting depth.
- **R6.** No file content appears in the bundle: no file bytes, no exported Google Docs conversions,
  no thumbnails, no QuickLook previews.
- **R7.** File and folder names are replaced by `name-<hex>` where `<hex>` is the first 8 bytes of
  `SHA-256(salt ‖ name)` and `salt` is 32 random bytes generated per bundle and never written into
  it. Two occurrences of one name are identical within a bundle and uncorrelated across bundles.
  Drive `fileId`s are included unredacted (they are opaque and needed to correlate with Drive).
- **R8.** The redaction in R5–R7 is applied by an allowlist: a field is included only if its key is
  on the allowlist. A newly added log field is excluded by default.
- **R9.** The menu bar sync-status popover's **Copy diagnostics** button copies a plain-text summary
  — the six checklist rows with their current state and metadata — to the pasteboard. It is a
  distinct, lighter action from R1 and is subject to R5–R7.

**Reporting to Apple (secondary)**

- **R10.** When running on macOS 15.4 or later, the report flow offers a separate, unchecked
  **Also send a report to Apple** control that calls
  `requestDiagnosticCollection(for:errorReason:completionHandler:)` with the identifier of the item
  the user is reporting about, or `.rootContainer` when there is none, and an `NSError` describing
  the observed symptom. Below macOS 15.4 the control is absent.
- **R11.** The control's copy states that macOS asks the user for permission, that the report goes
  to Apple and not to Scrim, and that macOS may decline. The completion handler's non-error result
  is reported as "macOS accepted the request" and never as "a report was sent" — per the header, a
  success return means the call was allowed, not that collection occurred.
- **R12.** R10 never blocks or gates R1. A failure, throttle, or decline from
  `requestDiagnosticCollection` leaves the saved bundle unaffected and produces no error alert.

**Verbose logging**

- **R13.** Settings → Advanced exposes a **Verbose sync logging** toggle, off by default. Its state
  and an expiry timestamp are persisted in the shared store so both the app and the extension read
  the same value.
- **R14.** Enabling verbose logging sets the expiry to now + 24 h. Both processes treat verbose
  logging as off once the expiry has passed, checked on process launch and on each state read; the
  toggle then renders off. No timer is required to survive a restart.
- **R15.** The toggle's hint states that it slows sync, and the UI shows the remaining time while it
  is on.

**Rebuild this location**

- **R16.** Settings → Advanced exposes **Rebuild this location…**, per account. It runs, in order:
  (a) preflight (R17); (b) `disconnect(reason:options: .temporary)`; (c)
  `waitForStabilization`; (d) `removeDomain(domain, mode: .preserveDownloadedUserData)`; (e) persist
  the returned `preservedLocation` to the shared store before any further step; (f) confirm via
  `getDomains` that the domain is gone; (g) `importDomain(newDomain, fromDirectoryAtURL:
  preservedLocation)`; (h) on `importDidFinish`, clear the persisted `preservedLocation` and
  `reconnect()`.
- **R17.** Rebuild is refused, with a named reason and no state change, when any of the following
  hold: an upload or download is in flight; the pending set is non-empty; any item carries unsynced
  local modifications; or the account is signed out. The refusal names which condition fired and how
  many items it covers.
- **R18.** `.preserveDownloadedUserData` (mode 2) is used rather than `.preserveDirtyUserData`
  (mode 1), because every dirty item is by definition materialized and mode 2 is the superset.
  `.removeAll` is never used by this feature.
- **R19.** Every file that was downloaded before a rebuild is downloaded after it, at the same path,
  with the same content. Pinned/offline roots are unchanged: the pin set is Scrim's own state keyed
  by Drive `fileId` and is not touched by domain removal.
- **R20.** If step (g) fails with `NSFeatureUnsupportedError` or any other error, Scrim calls
  `addDomain` for the new domain and surfaces the preserved directory to the user by name and path,
  with a Reveal in Finder action. Preserved content is never deleted by Scrim.
- **R21.** If the process is interrupted between (d) and (h), the persisted `preservedLocation` is
  detected on next launch and the user is offered resumption or reveal. A stranded preserved
  directory is never silently abandoned.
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
   `manifest.json` to the chosen path, and a network sniffer records zero outbound requests from the
   app or extension for the duration. (R1, R2)
2. With a known refresh and access token in the Keychain, a recursive byte search over every
   extracted file for either literal returns zero matches. (R5)
3. With a materialized file named `Q3-forecast.xlsx`, a recursive search for `Q3-forecast` and for
   the content's first 32 bytes both return zero matches, and ≥1 entry matches
   `name-[0-9a-f]{16}`. (R6, R7)
4. Two consecutive collections of an unchanged domain produce different `name-<hex>` for the same
   file. (R7)
5. As a non-admin account, collection succeeds and the bundle contains
   `system-logs-unavailable.txt`; as an admin, it contains ≥1 log entry whose subsystem is not
   Scrim's. (R4)
6. On macOS 14 the Also-send-to-Apple control is absent from the view hierarchy; on 15.4+ it is
   present and unchecked. Stubbing `requestDiagnosticCollection` to error leaves the saved bundle
   byte-identical and raises no alert. (R10, R12)
7. Enabling verbose logging, advancing the store clock past expiry, and relaunching both processes:
   the toggle reads off and the extension emits no verbose entries. (R13, R14)
8. With a download in flight, Rebuild returns a refusal naming the condition and item count,
   `getDomains` still returns the original domain, and no `removeDomain` call is made. (R17)
9. On an idle domain of 200 materialized files across 20 folders with 3 pinned roots, Rebuild
   completes; every file is materialized at its original path with an unchanged SHA-256 and the
   pinned-root set is identical. (R16, R19)
10. Injecting `NSFeatureUnsupportedError` at `importDomain`: the domain is re-added, the preserved
    directory retains all 200 files, and the UI shows its path with a working Reveal. (R20)
11. Killing the app between `removeDomain` and `importDomain`, then relaunching: the recovery prompt
    appears and names the preserved location. (R21)
12. A domain whose identifier has no account row is listed as stale on launch; a domain registered
    by a different provider is not listed. (R23)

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

## Open questions

- Should **Rebuild** first attempt the non-destructive `reimportItems(below: .rootContainer)`
  (`NSFileProviderManager.h:441`, macOS 11+) and only escalate to remove-and-re-add if the symptom
  persists? It repairs lost sync state with no relocation risk, but adds a second stage and a
  "did it work?" judgement the user has to make.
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
  will not think to look. R21 mitigates but does not eliminate this — it is the highest-severity
  path in the feature and needs the persisted-location write to land before removal is acknowledged.
- **`importDomain` re-import cost.** Every preserved item produces a `createItemBasedOnTemplate` call
  with `MayAlreadyExist`. On a large domain this is a long, opaque operation; if R22's matching logic
  is wrong it creates duplicates *in Drive*, not just locally.
- **The diagnostics promise is only as good as the redaction allowlist.** R8 makes new fields
  excluded by default, but a log line that interpolates a token into a message string bypasses field
  allowlisting entirely. The AC2 byte-search is the real gate and must run on every build.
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
