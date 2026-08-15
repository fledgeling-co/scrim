# Scrim — Marketing features

> Keep this current (CLAUDE.md rule): when a feature ships or changes, update its row in the same change. This file feeds the marketing site, release notes, and App Store copy — a stale row becomes a false public claim.

Each row pairs the feature with its benefit in the reader's terms and the proof (shipped behaviour, never aspiration). Pricing-relevant rows note their tier.

**Status vocabulary:** `spec'd` means a spec exists and nothing is built. **No row may claim `shipped` until its feature has merged**, because this file is read as public copy.

**Every `merged` row below meant "the unit is built and tested" and not "the product runs it" until
SCR-0020 (2026-08-15).** Nothing constructed the long-lived coordinators and no account record
survived a quit, so a merged feature was reachable only from its own test. That is now closed —
there is a composition root in each process and the account is a row in the shared store — but the
distinction is worth keeping in mind when reading a status: **`merged` still means unit-level
evidence, and every row that says "unconfirmed on device" is unconfirmed for the same reason it was
yesterday.** SCR-0020's own AC7 and AC8 are themselves device-gated and unrun.

| Feature | Benefit (reader's terms) | Proof / mechanics | Tier | Status |
|---|---|---|---|---|
| Whole Drive in the Finder | Every file is listed rather than downloaded, so the whole Drive uses no disk | One `NSFileProviderDomain` per account; the system creates dataless placeholders from enumerated metadata | Free | partly shipped — the location is registered (SCR-0004, merged); the files inside it are SCR-0005. **The immediacy overclaim was corrected on 2026-08-15**: the benefit column and the live copy both said the whole Drive was there "the moment you sign in", which is true in steady state and false during onboarding, exactly when a new user reads it. The product's own `state-rate-limited.html` shows a first sync at "11,780 of 18,402" and calls that normal for a big Drive, and `onboarding-first-sync` calls itself "the longest wait the product ever asks for". The claim now made is the one the product can keep: files are **listed, not downloaded**, so the Drive costs no disk. Corrected in all six places it shipped — `apps/web/app/page.tsx` (hero lede and the "Everything shows up" panel), `app/layout.tsx`'s `description` (so search and social carry the corrected line), this row, and the mocks `marketing-hero.html`, `marketing-how-it-works.html` and `onboarding-welcome.html` |
| Open anything on demand | Double-click a cloud-only file and it just opens, from any app | The kernel pauses the read, calls `fetchContents`, and unpauses when the bytes land — Finder's progress pie is the system's own | Free | merged and wired (SCR-0006) — `ContentFetcher` is constructed by SCR-0020's extension assembly, so the path exists at runtime. Unconfirmed on device: that the kernel actually calls us and that Finder draws its own progress pie are device checks |
| Saves that survive a crash | Edit a file in the Finder and it reaches Drive — and a 2 GB upload picks up where it stopped rather than starting again | `createItem` / `modifyItem` / `deleteItem` on the replicated extension; each transfer gets a durable queue row before the first byte, the resume offset moves only when Drive confirms it, and a create carries a Drive id minted up front so a replay can never make a second file | Free | merged and wired (SCR-0007) — `LocalChangeCoordinator` is constructed by SCR-0020's extension assembly. The row said "awaiting merge" long after it merged |
| Keep a folder offline | The folders you chose are still there on a plane, and after a reboot | Content policy `downloadEagerlyAndKeepDownloaded` with descendants inherited, **plus a durable fill**: the pin is recorded before any byte is requested, the queue is the pin set's own rows so an interrupted folder resumes where it stopped, and an item counts as offline only when macOS reports it materialized | Free — **no per-account limit is built** (SCR-0019 D7: the tier column is an unevidenced hypothesis, and a licence gate built to one is harder to remove than to add) | built, unconfirmed on device (SCR-0019) — the pin set, the policy, the fill and the resume are unit-tested; **that the policy actually reaches the system and prevents eviction is AC18, and that the commitment survives a reboot is AC10, neither of which has been run**. Do not publish this row as a working feature until both are recorded |
| Free up space, honestly | Reclaim disk without wondering what actually went | `evictItem` recurses on a directory and stops at the first child it cannot remove, having possibly already removed others — so a run reports a **count and a named blocker list**, never a boolean. The two figures come from different places: the blockers from the system's error, the bytes from a diff of two materialized-set enumerations, never from a free-disk delta | Free | built, unconfirmed on device (SCR-0016) — the taxonomy, the re-drive loop, the byte diff, the single-flight and the cache ceiling are unit-tested; **that a Finder invoke names exactly the right blockers is AC10, that Free Up Space on a pinned folder clears the pin and then evicts is AC11, and that pinned roots survive a system eviction is AC12(b) — none of which has been run**. Do not publish this row as a working feature until all three are recorded |
| Google Docs that don't lie | Docs and Sheets open where they're edited instead of pretending to be files you can edit offline | Shown as links; export is a separate read-only copy saved where you choose, and the 10 MB export ceiling is surfaced rather than hit silently | Free (links) / Pro (exports) | **links shipped; exports built and now wired, unconfirmed on device (SCR-0011)** — the export half was unreachable at every layer until 2026-08-15 and the row said `shipped`, which it was not. Fixed: the enumerator now reads the export catalogue and publishes `canExport` onto each item, which is what the action's static activation predicate tests, and the extension starts `ExportFormatRefresh` so the catalogue is populated at all. **The remaining gap is a device check**: that Export Copy actually appears in a Finder context menu on a Workspace file has never been seen by a person, so do not publish the export half until it has |
| Nothing is overwritten | Edit in two places and you lose neither version | The local bytes are uploaded as a **new** Drive file named `<name> (conflicted copy — <machine> — <d MMM>)`, and only once Drive has confirmed that file does the extension return the server's version as the final state. Byte-identical re-saves are suppressed by checksum, so an app's atomic save does not duplicate your file. No resolution ever deletes, trashes or overwrites either side | Free | shipped (SCR-0017) — detection, the conflict copy, the record and the menu-bar list; the live-domain passes need a device |
| A menu bar that tells the truth | See what's actually transferring, including what's queued | Queued work comes from our own store, because the system's pending set excludes newly created local files even during a long upload | Free | merged and wired (SCR-0008) — `MenuBarEnvironment` is constructed in `App.swift`, which is the shipping app but is Xcode-only and therefore outside the SPM gate, so nothing in `swift test` proves this one |
| Errors you can act on | Four different problems get four different fixes | Rate limiting, full Drive, full disk and revoked token are distinguished; three of them are labelled as normal operation | Free | merged, and the surface is wired (SCR-0018) — **this row carried a wrong correction of mine for part of 2026-08-15 and is fixed here.** I wrote that no surface renders the four classes. It does: `MenuBarModel` reads error rows through `StoreMenuBarDataSource`, which `MenuBarEnvironment` selects whenever the shared store opens, and groups them with `AttentionGrouping`. What is genuinely unwired is narrower — `RecoveryCoordinator`, which tells the system a cause has *cleared*, is constructed by nothing, so a resolved condition is dropped from the menu bar (its row goes) without the working set being signalled. Unconfirmed on device either way |
| Previews without downloading | Icon and gallery view show what a file looks like, using no disk and no download | `NSFileProviderThumbnailing` served from Drive's own `thumbnailLink` — never from local content, so nothing materializes. Thumbnail traffic runs on its own bounded scheduler with its own disk cache, and yields entirely to a download you started | Free | built, unconfirmed on device (SCR-0012) — the whole path is unit-tested against `AppCore`, but **that Finder asks us at all, and that the items stay dataless while previews render**, are device checks (AC14) that have not been run. Do not publish this row as a working feature until AC14 is recorded |
| Multiple accounts, side by side | Personal and work Drive both mounted, no switching | One domain per account — two Finder sidebar entries, added and removed independently, with `disconnect`/`reconnect` scoped per account. There is no "current account" anywhere in the product | Pro | partly shipped — the lifecycle is shipped (SCR-0004, merged); the entries only carry files once SCR-0005 enumerates |
| Find cloud-only files in Spotlight | Search finds files that were never downloaded | `NSFileProviderSearching`, verified present in the macOS 26.5 SDK; macOS 26+ only | Pro | built, unconfirmed on device (SCR-0013, merged) — the whole path is unit-tested and the domain opt-in is set at registration, but **that the system actually asks us, and that a never-enumerated result renders**, are macOS 26 device checks that have not been run. Do not publish this row as a working feature until AC1 is recorded |

## Pricing (decided 2026-08-15)

**$9.99, with a "Skip payment" link underneath that genuinely works.** No trial, no account, no
locked features and no reduced build behind the free path; paying gets you exactly what skipping
gets you. Choosing to skip reveals a short message asking, once, for support another way, with
links to the maintainer's public profiles.

This replaces the two-tier Free/Pro hypothesis that sat here as a placeholder. **The tier column in
the table above is therefore stale** and describes a split that is not the model; it is left in
place only until each row is re-checked, and it must not be published.

Three things that were listed as prerequisites resolved rather than blocking:

1. **Distribution is Developer ID** (decided 2026-08-15), so there is no store commission in the
   floor and no review gate on updates. Notarisation applies.
2. **The OAuth scope carries no assessment cost today.** Scrim runs unverified under Google's
   personal-use exception, so no verification and no CASA applies; and if verification is sought
   later, the assessment attaches to apps accessing restricted data "from or through a third-party
   server", which Scrim has none of. `docs/OAUTH-VERIFICATION.md` records both, and the second is
   flagged as a thing to confirm with Google rather than assume.
3. **The commercial research pass did not happen and is not what set the price.** $9.99 is the
   owner's decision for a personal project, not a market-derived figure, and nothing on the site
   claims otherwise. If it is ever positioned against competitors, that pass is still owed, with
   vendor pricing verified against each vendor's own page rather than an aggregator.

**What is not built:** there is no checkout. `checkoutUrl` is null until
`NEXT_PUBLIC_CHECKOUT_URL` names a real https endpoint, and the buy control is **absent** rather
than dead while that is so, for the same reason R20 ships no download button without a working URL.
The skip path works today because skipping needs nothing.
