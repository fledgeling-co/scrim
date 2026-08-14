# Scrim — Overview

> Keep this current (CLAUDE.md rule): it is the product's source of truth for positioning and scope, and the grounding for `docs/MARKETING-FEATURES.md`, the feature briefs, and the marketing site. Claims marked *(research)* must cite a report in `docs/deep-research/`.

## What it is

Mount Google Drive natively into macOS Finder — dataless files, real progress, and offline pinning that survives a reboot.

## Who it's for

Someone whose working files live in Google Drive and whose working *day* lives in the Finder. Concretely: a Mac user with a Drive large enough that syncing all of it is absurd, who nonetheless wants to open any of it from a Save dialog, a Terminal path, or Spotlight — without first going to a browser tab to find and download it.

The moment they reach for it is the mismatch: Drive is where the files are, and the Finder is where everything else expects files to be.

## The problem

The category already exists — Google ships Drive for Desktop, and Dropbox migrated its own client onto Apple's File Provider framework, relocating its folder under `~/Library/CloudStorage` and accepting macOS's own sync throttling in exchange for native integration *(research: `perplexity.md` §1, citing Dropbox's migration notes)*. So the problem is not "no way to see Drive in Finder".

The problem is that the seams show, and three of them are load-bearing:

1. **Offline is coarse.** Marking things for offline use is per-item or all-or-nothing, and the state is hard to inspect — Apple's own pinning implementation stores it in an undocumented extended attribute with the consequence that "keeping track of pinned files and the space they occupy is currently not possible" without an exhaustive scan *(research: `claude-local.md` §2.2)*.
2. **Google Docs are a lie in a file browser.** They carry no checksum and no revision id, and exporting one is a conversion capped at 10 MB *(research: `claude-local.md` §2.4, `openai-gpt56.md` §1.8)*. Any client that shows them as ordinary files is setting up data loss.
3. **Failures are undifferentiated.** Rate limiting, a full Drive, a full disk and a revoked token need four different responses, and three of them are not faults at all.

## How Scrim answers it

It is a replicated File Provider extension, which is the only supported architecture on macOS — Apple's reference says plainly "Don't use the `NSFileProviderExtension` class in macOS" *(research: all five backends)*. The system owns the local replica, the dataless placeholders, and eviction; Scrim owns the sync.

The product is shaped by one asymmetry in that framework: **`evictItem` on a directory recurses, and there is no matching call to fill one.** macOS can empty a folder tree in a single call and cannot fill one. So freeing space is instant, while keeping a folder offline is a tracked commitment — pre-flight size warning, visible progress, durable resume across a restart, and a pin set that is queryable by construction rather than reconstructed by scanning.

Google Docs are shown as what they are: links that open where they are edited, with export as a separate, explicit, read-only copy.

The four failure classes get four different surfaces, and the three that are normal operation say so.

## Surfaces

- **`apps/macos`** — the product. A File Provider extension (the sync engine, launched by the system) plus a `MenuBarExtra` host app that observes and commands it. Quitting the host does not stop sync.
- **`apps/web`** — the marketing site, and the privacy and terms pages that Google's OAuth verification requires before we can ship at all.
- **`packages/design-tokens`** — the single source of the palette in `DESIGN.md`.

## Market context *(research)*

**This section is not yet grounded and must not be treated as if it were.** The five-backend corpus in `docs/deep-research/` is a *technical* panel — how to build a File Provider client on macOS 26 — commissioned for that purpose and read in full. It contains no competitive analysis, no pricing survey, and no market sizing.

What the corpus does establish about the field, in passing and with citations:

- Google ships **Drive for Desktop**, and its handling of Workspace-native files as web shortcuts is the behaviour Scrim deliberately matches *(`claude-local.md` §2.4)*.
- **Dropbox** has migrated to File Provider and publicly documents the consequences: the folder moves under `~/Library/CloudStorage`, only files explicitly marked available-offline occupy disk, and macOS itself throttles transfers on battery or under thermal load *(`perplexity.md` §1)*.
- **Nextcloud's** macOS client is the strongest available open-source validation of the four-target topology this project uses *(`claude-local.md` §1.3)*.

Not established, and deliberately not asserted: what any competitor charges, how large the addressable market is, or what share of a typical Drive is Workspace-native — that last one bounds what "offline" can honestly promise and is called out as a required audit in `SCR-workspace-docs`.

**Before any pricing or competitive claim reaches the marketing site, a separate commercial research pass has to happen.** Vendor pricing in particular must be checked against the vendor's own page rather than an aggregator.

## Positioning in one line

Google Drive that behaves like a disk — every file present, nothing downloaded until you ask, and the offline folders you chose still there after a reboot.
