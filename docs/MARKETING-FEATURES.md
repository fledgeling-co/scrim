# Scrim — Marketing features

> Keep this current (CLAUDE.md rule): when a feature ships or changes, update its row in the same change. This file feeds the marketing site, release notes, and App Store copy — a stale row becomes a false public claim.

Each row pairs the feature with its benefit in the reader's terms and the proof (shipped behaviour, never aspiration). Pricing-relevant rows note their tier.

**Status vocabulary:** `spec'd` means a spec exists and nothing is built. **No row may claim `shipped` until its feature has merged**, because this file is read as public copy.

| Feature | Benefit (reader's terms) | Proof / mechanics | Tier | Status |
|---|---|---|---|---|
| Whole Drive in the Finder | Every file is there the moment you sign in, using no disk | One `NSFileProviderDomain` per account; the system creates dataless placeholders from enumerated metadata | Free | partly shipped — the location is registered (SCR-0004, merged); the files inside it are SCR-0005 |
| Open anything on demand | Double-click a cloud-only file and it just opens, from any app | The kernel pauses the read, calls `fetchContents`, and unpauses when the bytes land — Finder's progress pie is the system's own | Free | spec'd (SCR-0006) |
| Saves that survive a crash | Edit a file in the Finder and it reaches Drive — and a 2 GB upload picks up where it stopped rather than starting again | `createItem` / `modifyItem` / `deleteItem` on the replicated extension; each transfer gets a durable queue row before the first byte, the resume offset moves only when Drive confirms it, and a create carries a Drive id minted up front so a replay can never make a second file | Free | built, awaiting merge (SCR-0007) |
| Keep a folder offline | The folders you chose are still there on a plane, and after a reboot | Content policy `downloadEagerlyAndKeepDownloaded` with descendants inherited, **plus a durable fill**: the pin is recorded before any byte is requested, the queue is the pin set's own rows so an interrupted folder resumes where it stopped, and an item counts as offline only when macOS reports it materialized | Free — **no per-account limit is built** (SCR-0019 D7: the tier column is an unevidenced hypothesis, and a licence gate built to one is harder to remove than to add) | built, unconfirmed on device (SCR-0019) — the pin set, the policy, the fill and the resume are unit-tested; **that the policy actually reaches the system and prevents eviction is AC18, and that the commitment survives a reboot is AC10, neither of which has been run**. Do not publish this row as a working feature until both are recorded |
| Free up space, honestly | Reclaim disk without wondering what actually went | `evictItem` recurses on a directory; partial failures are reported with the specific blockers named, never as a boolean | Free | spec'd (SCR-0016) |
| Google Docs that don't lie | Docs and Sheets open where they're edited instead of pretending to be files you can edit offline | Shown as links; export is a separate read-only copy saved where you choose, and the 10 MB export ceiling is surfaced rather than hit silently | Free (links) / Pro (exports) | shipped (SCR-0011) |
| Nothing is overwritten | Edit in two places and you lose neither version | The local bytes are uploaded as a **new** Drive file named `<name> (conflicted copy — <machine> — <d MMM>)`, and only once Drive has confirmed that file does the extension return the server's version as the final state. Byte-identical re-saves are suppressed by checksum, so an app's atomic save does not duplicate your file. No resolution ever deletes, trashes or overwrites either side | Free | shipped (SCR-0017) — detection, the conflict copy, the record and the menu-bar list; the live-domain passes need a device |
| A menu bar that tells the truth | See what's actually transferring, including what's queued | Queued work comes from our own store, because the system's pending set excludes newly created local files even during a long upload | Free | spec'd (SCR-0008) |
| Errors you can act on | Four different problems get four different fixes | Rate limiting, full Drive, full disk and revoked token are distinguished; three of them are labelled as normal operation | Free | spec'd (SCR-0018) |
| Previews without downloading | Icon and gallery view show what a file looks like, using no disk and no download | `NSFileProviderThumbnailing` served from Drive's own `thumbnailLink` — never from local content, so nothing materializes. Thumbnail traffic runs on its own bounded scheduler with its own disk cache, and yields entirely to a download you started | Free | built, unconfirmed on device (SCR-0012) — the whole path is unit-tested against `AppCore`, but **that Finder asks us at all, and that the items stay dataless while previews render**, are device checks (AC14) that have not been run. Do not publish this row as a working feature until AC14 is recorded |
| Multiple accounts, side by side | Personal and work Drive both mounted, no switching | One domain per account — two Finder sidebar entries, added and removed independently, with `disconnect`/`reconnect` scoped per account. There is no "current account" anywhere in the product | Pro | partly shipped — the lifecycle is shipped (SCR-0004, merged); the entries only carry files once SCR-0005 enumerates |
| Find cloud-only files in Spotlight | Search finds files that were never downloaded | `NSFileProviderSearching`, verified present in the macOS 26.5 SDK; macOS 26+ only | Pro | built, unconfirmed on device (SCR-0013, merged) — the whole path is unit-tested and the domain opt-in is set at registration, but **that the system actually asks us, and that a never-enumerated result renders**, are macOS 26 device checks that have not been run. Do not publish this row as a working feature until AC1 is recorded |

## Pricing (recommendation)

**There is no pricing recommendation yet, and the two-tier split shown in `design/mocks/html/marketing-pricing.html` is a placeholder, not a decision.**

The research corpus is technical; it contains no competitor pricing and no willingness-to-pay evidence, and the tier column above is a first guess at what separates a useful free product from a paid one — not an evidenced boundary. Publishing it as-is would make a public claim with nothing behind it.

What has to happen first:

1. A commercial research pass on the category, with **vendor pricing verified against each vendor's own page** rather than an aggregator.
2. A decision on distribution — Mac App Store takes a commission and adds a review gate; Developer ID does not and adds notarization. That changes the floor.
3. The Google OAuth scope decision, because restricted scopes carry an **annual third-party security assessment** whose cost lands on whatever this is priced at.

Until those land, treat the tier column as a working hypothesis for internal planning and keep it off the site.
