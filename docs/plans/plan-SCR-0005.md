# plan-SCR-0005 — Listing Drive and tracking changes

**Spec:** `docs/specs/spec-SCR-0005.md` (OQ3 and the token-expiry question settled 2026-08-15 from
Google's own docs) · **Surface:** macos · **Mocks:** `onboarding-first-sync.html`, `settings-sync.html`
**Depends on:** SCR-0001 (store, merged), SCR-0002 (token, merged), SCR-0004 (domain, building)

## Shape

This is the largest logic item in the project and it blocks seven others, so the plan is organised
around keeping as much of it as possible out of the extension and inside `swift test`.

1. **The Drive client is a protocol, and every request goes through one place.** `DriveListing` with a
   `URLSession` implementation and a recording double. The client — not each call site — applies
   `supportsAllDrives=true`, the field mask, and the resource key header. SCR-0007's review found the
   `supportsAllDrives` omission at *four* call sites; centralising it is why that cannot recur here.
2. **Change application is a pure function.** `apply(changes:to:) -> StoreDelta` maps a Drive change
   page onto row operations plus the set of containers to signal. No framework type, no network, no
   store — so clause 16's trash-is-a-reparent rule, clause 19's signalling rule and clause 6's case
   disambiguation are all table tests.
3. **The anchor is an opaque generation key, and only one file knows that.** `SyncAnchor` encodes and
   decodes it; nothing else constructs anchor bytes. Per-drive tokens live in rows and never in the
   anchor, so AC13's 500-byte assertion has one place to guard.
4. **Enumerators are thin.** Four kinds, each a shell over the pure layer plus paging state. The
   enumerator itself should be the least interesting code in the item.

## The delta loop is per change log, and that is now settled

Google's `about-changelogs`: *"After a file is moved to a shared drive, that shared drive change log
continues logging changes for that file, not the user change log."* So the loop reads **N+1 logs** —
the user log plus one per shared drive — each with its own `startPageToken` from
`changes.getStartPageToken(driveId:)` and its own row keyed `(domain_id, driveId)`.

Two consequences the implementation must not lose:

- **Failure is per log.** One shared drive returning `5xx` must not stop the others and must not
  touch their tokens. A single try/catch around the whole tick is wrong.
- **The anchor cannot carry the tokens.** Ten drives' tokens exceed 500 bytes, and an oversized anchor
  is treated as *permanently expired* with no error reported — the silent failure AC13 exists for.

`getStartPageToken`'s response documents that the returned token *"doesn't expire"*, so clause 17's
discard path is a guard against rejection, not a routine event, and must not fire on a transient
fault.

## Files

**Add — `Sources/AppCore/Drive/`**

| File | Holds |
|---|---|
| `DriveListing.swift` | protocol + `RecordingDriveClient`; `supportsAllDrives`, the field mask (including `shared`, `ownedByMe` for SCR-0009 and `resourceKey` for SCR-0011) and `X-Goog-Drive-Resource-Keys` applied **here**, once |
| `DriveClient.swift` | `URLSession` implementation; 100-unit `files.list`, `changes.list`, `changes.getStartPageToken` |
| `DriveError.swift` | the clause 17 discriminator: **only** a `400`/`404` whose body names the page token discards it; `401`, `403`, `408`, `429`, every `5xx` and every transport failure are transient and leave the token byte-identical |
| `Backoff.swift` (reuse SCR-0002's) | truncated exponential, full jitter, 64s cap |

**Add — `Sources/AppCore/Enumeration/`**

| File | Holds |
|---|---|
| `ItemIdentifier.swift` | `gdrive:<domainUUID>:<driveId-or-myDrive>:<fileId>`, parse and format, with the `[/:]` refusal |
| `NameDisambiguator.swift` | clause 6, ordered by ascending `fileId` byte-wise — the ordering key is what makes it identical on every run and every machine |
| `CanonicalParent.swift` | clause 7's lowest-sorting parent id |
| `ItemMapping.swift` | Drive file → item fields; `contentVersion` from `md5Checksum` else `headRevisionId`, **never** Drive `version` (SCR-0007 R16 inverted this and SCR-0017 carries it as blocker B1) |
| `ChangeApplication.swift` | the pure `apply(changes:) -> StoreDelta`; trash is a `didUpdate` reparent to `.trashContainer`, permanent removal is `didDeleteItems` |
| `SyncAnchor.swift` | the generation key; the only constructor of anchor bytes |
| `PageCursor.swift` | clause 8's ≤500-byte page; spills continuation state to the store and carries a fixed-width key when it would not fit |
| `DeltaLoop.swift` | per-log tick, interval read from the store each tick (clause 22), per-log isolation, backoff, rate-limited state written not raised |
| `FirstSyncProgress.swift` | clause 26's counted-so-far and the derived estimate, written with its is-an-estimate flag |

**Add — `Sources/FileProviderExtension/Enumerators/`** (Xcode-compiled): `RootEnumerator`,
`FolderEnumerator`, `WorkingSetEnumerator`, `TrashEnumerator`, each a shell over the above.

**Change:** SCR-0001's schema — the `(domain_id, file_id)` key correction is a **prerequisite** (see
below), plus `drive_id` and `resourceKey` columns and the working-set membership table clause 20
names, which SCR-0001's table list does not have.

## Prerequisites — do these first, they are not cleanup

1. **The domain-key schema fix.** `items` and `pins` ship keyed on `file_id` alone. Two accounts that
   both belong to one shared drive see the same `fileId`, and this item is what populates `items`, so
   after it runs the fix stops being a migration edit and becomes a data migration.
   `ORCHESTRATOR.md`'s deferred table carries it.
2. **The working-set membership table** (spec clause 20) — SCR-0001 has no such table, and the
   removal rule must be "remove when no reason remains", not "remove when not materialized", or
   SCR-0015/0007/0017 cannot add their reasons later without a schema change.
3. **The field mask and the item row are a shared contract, and three downstream specs have already
   been found depending on fields neither carries.** Widening `fields` on a `files.list` /
   `changes.list` does **not** change the call's quota cost, so the only reason any of these is
   missing is that nobody wrote them down. Capture and persist, at minimum:

   | Field | Needed by | What breaks without it |
   |---|---|---|
   | `drive_id` | SCR-0005 itself | the item identifier is not reconstructible |
   | `resourceKey` | SCR-0011 c18/c22 | link-shared export fails and shortcut resolution 404s into the `.glink` fallback, while open-in-browser keeps working because `webViewLink` embeds the key |
   | `shared`, `ownedByMe` | SCR-0009 Q1 | the Sharing decoration cannot be computed |
   | `thumbnailLink`, `thumbnailVersion`, `hasThumbnail` | SCR-0012 R3 | **every item reads as "no thumbnail"** — the fallback fires only on a *missing row*, and after enumeration every row exists, so Finder shows no previews at all and SCR-0012's AC1/AC3b stay green over it |

   The pattern is worth naming because it has now produced three separate defects: a downstream spec
   assumes a field, SCR-0005 does not request it, SCR-0001 has no column for it, and the downstream
   spec's own acceptance criteria cannot see the gap because "field absent" and "feature has nothing
   to show" are indistinguishable from inside that spec. **Any spec that needs a Drive field must add
   it here**, and this plan's field mask is the single list to check against.

## Order

1. `ItemIdentifier`, `NameDisambiguator`, `CanonicalParent`, `ItemMapping` — pure, and they pin the
   two irreversible user-visible decisions (names and canonical parent) before anything writes rows.
2. `SyncAnchor` + `PageCursor` with the 500-byte assertions (AC13) — before any enumerator can emit
   an oversized one.
3. `DriveListing` + `DriveError` + the discriminator table (AC14).
4. `ChangeApplication` + the signalling set (AC7, AC12).
5. `DeltaLoop` (AC4, AC10, AC11, AC15, AC16).
6. The four enumerators (AC1, AC2, AC8).
7. `FirstSyncProgress` (AC clause 26/27).

## Tests (`Tests/AppCoreTests/Enumeration/`, `…/Drive/`)

Everything except AC6 runs under `swift test` against `RecordingDriveClient` and a temp store.

- **AC13 is the one to write first and never weaken**: a serialised anchor and a serialised page are
  each ≤500 bytes for an account with **10 shared drives and a maximum-length token**, asserted on the
  exact bytes handed to `finishEnumeratingChanges(upTo:)` / `finishEnumerating(upTo:)`. An oversized
  anchor is treated as expired forever and reports no error, so nothing else catches it.
- **AC14** is a table over `401`, `403`, `429`, `500`, a `400` not naming the token, a `404` not
  naming the token, and a dropped connection: each leaves the stored token **byte-identical** and
  raises no `syncAnchorExpired`. Only the two token-naming bodies discard. Assert byte equality, not
  "the token is still set".
- **AC7** asserts one signal, working-set only: exactly one `signalEnumerator(for:)` call carrying
  `NSFileProviderWorkingSetContainerItemIdentifier`, and **no** call carrying a folder identifier.
  The header says other container identifiers are ignored on a replicated extension, so a per-folder
  call is not merely redundant — it does nothing, and asserting it would have made the suite green
  over discarded calls. Membership is asserted separately, and it is what actually delivers the
  change to the folder on screen.
- **AC9** determinism: the same corpus enumerated twice, and on a second store, yields an identical
  name→`fileId` assignment. Distinctness alone would pass a non-deterministic scheme.
- **AC12** trash is `didUpdate` with `parentItemIdentifier == .trashContainer` and the item leaves its
  old parent's enumeration; permanent delete is `didDeleteItems`. These are different callbacks and
  conflating them is the defect SCR-0007's review found on the write side.
- **AC17** canonical parent stable across re-enumeration *and* across an extension relaunch.
- **AC6** is the memory curve (100k within 15% of 10k) and needs the synthetic corpus; it is a
  measurement, not a unit test, and produces the baseline it later regresses against.

## Boundaries stubbed, and why

| Boundary | Protocol | Unverified until |
|---|---|---|
| Drive HTTP | `DriveListing` | a real account with a registered client id |
| `NSFileProviderChangeObserver` | our own recorder | a registered domain (SCR-0004) |
| `signalEnumerator` | `SyncSignalling` | a registered domain |
| Real 429/403 pacing | — | a live large Drive; AC10 asserts our own gaps, not Drive's behaviour |

## Carried decisions

OQ3 (per-drive change logs) and the start-token expiry question are settled in the spec from Google's
own documentation and are not reopened here. `changes.list` history retention remains genuinely
unknown — all four Google pages were read and none documents it — so clause 17 is built as specified
and the retention question is answered by measurement rather than blocking the build.
