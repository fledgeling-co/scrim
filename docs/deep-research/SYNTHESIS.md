# Research synthesis — Google Drive in Finder (G-001)

Source corpus: `~/Dev/dossier/dataless/docs/deep-research/` — five backends, $9.70, read in full
2026-08-14. This file is the durable record; the reports themselves are the authority.

| Backend | Sources | Quality |
|---|---|---|
| `claude-local` (free) | 51 | **Best.** Quotes primary docs verbatim, flags its own gaps, discards SEO sources explicitly |
| `openai-gpt56` | 96 | **Best on architecture.** Full target layout, ownership table, benchmark plan |
| `gemini` | 52 | Mixed. Right about `NSFileProviderSearching`; sources it from a Dropbox forum. Keeps the wrong version premise |
| `perplexity` | ~19 | Weakest. Verbose, Dropbox-forum sourced, asserts `startPageToken` "does not expire" (undocumented) |
| `xai-grok` | 10 | Thin. Correct but adds nothing the others don't cover |

## What all five agree on

`NSFileProviderReplicatedExtension` is the only option. Apple's own reference says "Don't use
the `NSFileProviderExtension` class in macOS." FinderSync decorates, it does not provide. FSKit
is for on-disk volume formats. FUSE is dead on Apple Silicon.

One `NSFileProviderDomain` per Google account — it is the Finder sidebar entry. Item identity is
the Drive `fileId`, never a path. The sync anchor **is** the Drive `startPageToken`, serialised.
Topology is host app (MenuBarExtra) + extension + shared App Group container + shared Keychain
access group, and neither process's in-memory state may be authoritative.

Google Workspace docs are not blobs. No `md5Checksum`, no `sha256Checksum`, no `headRevisionId`.
`files.export` is hard-capped at **10 MB**. Ship them as web shortcuts; export is an explicit,
separate, read-only copy.

Drive webhooks need a publicly reachable HTTPS endpoint with a CA-issued cert. A desktop client
cannot have one. So: poll, or run a relay backend. **This is the one finding that changes the
product's cost structure**, and it is a scope decision rather than a technical one.

## The three disagreements that change the build

**1. How recursive "Make Available Offline" works.** There is no bulk download API.

- `claude-local`: mark the folder `.downloadEagerlyAndKeepDownloaded`, mark descendants
  `.inherited`, persist the pin set in your own DB, and let the system drive materialization.
  "You never own a recursion, so you cannot starve a thread pool."
- `openai-gpt56`: the public API documents no recursive primitive, so build a durable
  SQLite-backed bounded work queue and issue `requestDownloadForItem` per item.
- `gemini` / `perplexity` / `xai`: manual bounded queue, same as gpt-5.6.

Nobody documents how aggressively the system materializes an `.inherited` subtree, or how that
interacts with Drive's 325,000 units/min/user ceiling. **Prototype both on a ≥10k-item tree and
measure** — this is a P0 spike, not a design meeting.

**Asymmetry worth building the product around:** `evictItem` on a directory *is* natively
recursive; download is not. The system can empty a tree in one call and cannot fill one.

**2. `NSFileProviderNamespacePolicy.materializeEagerly`.** `openai-gpt56` cites it as a Beta API
offering native folder-level eager materialization. No other backend mentions it, and a prior
verification against this machine's macOS 26.6 SDK headers found **no such symbol anywhere**.
Re-verify against the SDK before any design depends on it. If it does not exist, gpt-5.6's
"gate it behind availability" advice is moot and the choice in (1) is forced.

**3. Shared SQLite across the App Group.** `gemini` calls it the industry standard and supplies
WAL tuning. `claude-local` returns INSUFFICIENT_EVIDENCE — no Apple documentation or first-party
benchmark establishes that WAL across a File Provider extension and its host is safe on macOS,
and notes Nextcloud ships XPC for control messaging rather than a shared DB. Resolve empirically.

Settle all three by reading the SDK headers on this machine before trusting any backend. That
method already beat the whole panel once on this subject.

## Facts to design against

**Free from the framework.** The Finder download pie chart is a side effect of `fetchContents`
not having called its completion handler — return a live `Progress` wired to the
`URLSessionDownloadTask` and the bar moves. Atomic saves are handled: the kernel detects safe
saves and remaps identifiers, surfacing `modifyItem` rather than delete+create. Do not implement
rename heuristics; they fight the framework.

**Pause/resume is `disconnect(reason:)` / `reconnect()`**, not a custom XPC command — the system
then shows the reason in Finder instead of your extension generating error state.

**`globalProgress(for:)`** updates on the main queue and **must be retained**; not retaining it
is the classic cause of a menu-bar readout that never moves.

**The pending set is a stuck-work view, not a work-in-progress view.** A new local file never
appears in it, even during a multi-minute upload. A menu bar built only on it shows an empty
queue mid-transfer.

**`fetchContents` has three contract terms that are easy to violate:** the returned URL must be
on the same volume as `temporaryDirectoryURL()`; the returned `contentVersion` must match the
requested version; and `noSuchItem` makes the system delete the local copy while other errors are
treated as transient and retried.

**One badge per category** (`Badge`, `Sharing`, `FolderBadge`) — a four-state sync machine must
resolve to a single winning decoration. Cloud-only and downloading are already drawn by the
system from `isDownloaded`/`isDownloading`; spend the custom badge budget on states the system
does not model.

**A custom action with no predicate never appears.** Use `TRUEPREDICATE` to always show it.

**Drive economics are the real ceiling.** 325,000 units/min/user; `files.list` = 100 units,
download = 200, `files.get` = 5, `files.update` = 50. 750 GB/day upload. Resumable above 5 MB,
chunks in multiples of 256 KB, session URI expires after a week, and **any 4xx mid-session means
restart the whole upload**.

**OAuth:** loopback redirect only — custom URI schemes are no longer supported and OOB is gone.
PKCE `code_challenge_method` **defaults to `plain` if omitted**; set S256 explicitly. Store the
refresh token with `kSecAttrAccessibleAfterFirstUnlock`, because `fileproviderd` can launch the
extension before the user ever interacts with the app.

**Case sensitivity is a real trap.** File Provider compares filenames case-insensitively even on
case-sensitive volumes; Drive permits `Report.pdf` and `report.pdf` in one folder.

**Entitlements:** App Sandbox, App Groups, `keychain-access-groups`, `network.client` on both
targets. `com.apple.developer.fileprovider.testing-mode` is dev-only and **must be stripped before
TestFlight/MAS**; testing mode is fixed at `add()` and changing it means removing the domain.

**Tahoe adds nothing to File Provider.** Apple's File Provider updates page has no entry after
June 2024, and the macOS 26 release notes carry no File Provider section. Target the macOS 15 API
set. The one exception is `NSFileProviderSearching`, verified in the SDK at `macos(26.0)`,
macOS-only, which lets Spotlight query cloud-only items through the provider.

**Version premise:** Tahoe is **macOS 26**. Two of five reports keep saying "macOS 16" and are
wrong; it matters for every `@available` you write.

## What nobody knows

Spotlight indexing semantics for dataless items. Whether QuickLook forces materialization (if it
does, column-view browsing silently downloads folders). Any documented macOS memory limit for
extension processes — the widely-cited 20 MB is iOS-scoped, developer-reported, and Apple's DTS
declined to confirm it. Enumeration throughput at 100k+ items. `changes.list` history retention
and whether a stored page token ever expires.

Design as though a memory limit exists regardless: stream to disk, never buffer file bodies,
paginate every enumeration, memory-map local reads, keep durable state in SQLite. The cost is
near zero and the failure mode is an unattributable extension crash.

## Product shape this implies

The highest-risk boundary is not file transfer, it is **semantic mismatch**: Drive's blob model
maps well onto Finder; Docs/Sheets/Slides, shortcuts, shared-drive permissions and concurrent
editing do not map onto a mutable POSIX tree. Narrow first-release semantics deliberately rather
than pretending every Drive object is a file.

Audit a real corpus before promising offline: if Workspace-native files dominate a typical Drive,
"available offline" is largely unachievable in the terms users expect, and that should shape the
promise rather than be discovered post-launch.
