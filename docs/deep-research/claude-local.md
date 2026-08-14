---
title: "macOS FileProvider architecture for Google Drive sync"
run_id: dr_98c6d53a078c920c
question: "Comprehensive Technical Architecture & Implementation Guide for building a native macOS Tahoe / Sonoma (macOS 15/16) Google Drive Client using Apple FileProvider Framework (NSFileProviderReplicatedExtension):\n\n1. macOS FileProvider Architecture & Modern Extension Lifecycle:\n   - NSFileProviderReplicatedExtension vs legacy FileProvider / FUSE / FinderSync in macOS 14/15/16 Tahoe.\n   - Domain lifecycle (NSFileProviderDomain, NSFileProviderManager, addDomain, removeDomain, signalEnumerator).\n   - Multi-process architecture: Host App (SwiftUI MenuBarExtra/Settings) vs Extension process vs XPC Services vs Shared App Group / Shared SQLite (GRDB) storage.\n   - Working set management, root container hierarchy, and delta enumeration (NSFileProviderChangeObserver).\n\n2. On-Demand Materialization, Eviction & Recursive Directory Downloading:\n   - Handling dataless/placeholder files vs fully materialized files (fetchContentsForItemWithIdentifier, createItemBasedOnTemplate, modifyItem).\n   - How to implement recursive folder download / \"Pin for Offline\" / \"Make Available Offline\" across deep hierarchies without blowing memory or hitting thread pool starvation.\n   - Eviction mechanics (NSFileProviderManager.evictItem(identifier:), handling purgeable space, cache policies).\n   - Handling Google Workspace proprietary files (Google Docs, Sheets, Slides with mime type application/vnd.google-apps.* - web URL shortcuts vs export formats).\n\n3. Finder Native UI Integration, Badges, Progress & Status:\n   - Native Finder progress reporting (NSProgress publishing, byte counting, pie-chart progress in Finder columns/list view, Finder status bar).\n   - Item decorations and badges (NSFileProviderItemDecorating, decoration identifiers, custom badge icons for syncing, synced, cloud-only, error).\n   - Finder Context Menu actions (NSFileProviderCustomAction, \"Keep Downloaded\", \"Evict / Free Up Space\", \"Copy Google Drive Link\", \"Share\").\n   - QuickLook, thumbnail generation (fetchThumbnailsForItemIdentifiers), and Spotlight metadata indexing.\n\n4. Menu Bar Companion App & Sync Status Monitoring:\n   - Architecture for a lightweight, high-performance macOS Menu Bar app (SwiftUI MenuBarExtra / NSStatusItem).\n   - Real-time communication between the FileProvider Extension and the Menu Bar app (XPC, Darwin Notifications, Shared Memory/File, or App Group Database observation).\n   - Presenting live sync queues, upload/download throughput, progress bars, pause/resume sync, storage quota visualization, error/conflict resolution UI, and multi-account switching.\n\n5. Google Drive API v3 Integration & Sync Engine:\n   - OAuth 2.0 with PKCE and secure token storage in macOS Keychain (Shared Keychain Access Group).\n   - Delta sync & change tracking: changes.list with startPageToken, push notifications (webhooks/Cloud PubSub vs polling fallback), rate-limit handling (429 exponential backoff, userRateLimitExceeded).\n   - Upload & download mechanics: Resumable chunked uploads, multipart uploads, md5Checksum verification, ETag/version matching.\n   - Conflict resolution strategies (local vs remote collisions, simultaneous edits, revision tracking).\n\n6. macOS Tahoe / Modern macOS Edge Cases, Performance & Security:\n   - Sandboxing requirements, Entitlements (com.apple.developer.fileprovider.testing-mode, App Groups, Keychain, Network Client).\n   - File system events, xattr (extended attributes) management, handling atomic file saves by apps (e.g. TextEdit, Xcode, Office).\n   - Performance benchmarks, memory constraints on extension processes (macOS memory limits for FileProvider extensions), disk I/O optimization."
provider: local-claude
model: Claude Code
tier: fast
archetype: technical
sources: 51
tools: [google_search, url_context, code_execution]
estimated_cost_usd: 0.00
completed: 2026-08-14T10:40:36.157Z
---
## Executive Summary

- **(High Confidence) There is exactly one supported architecture, and the decision is not close.** `NSFileProviderReplicatedExtension` is the only File Provider surface available on macOS: the legacy `NSFileProviderExtension` class ships for iOS/iPadOS/Mac Catalyst/visionOS only and Apple's own reference states "Don't use the `NSFileProviderExtension` class in macOS" [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderextension). FinderSync is a UI-decoration framework, not a provider [developer.apple.com](https://developer.apple.com/documentation/findersync); FSKit (macOS 15.4+) targets on-disk volume formats via `FSVolume`/`FSContainer`, not cloud sync [developer.apple.com](https://developer.apple.com/documentation/FSKit); FUSE is out of scope and unshippable under Apple Silicon security policy.

- **(High Confidence) Correct the version premise before planning.** macOS Tahoe is **macOS 26**, not 15 or 16. Sonoma = 14, Sequoia = 15, Tahoe = 26 [developer.apple.com](https://developer.apple.com/documentation/macos-release-notes/macos-26-release-notes). This matters for every `@available` annotation you write.

- **(Medium Confidence) FileProvider's API surface has been frozen since macOS 15 (June 2024).** Apple's official *File Provider updates* page has no entry after June 2024 — its newest items are known-folder sync (`claimKnownFolders`, `NSFileProviderKnownFolders`) and external-volume domains (`init(displayName:userInfo:volumeURL:)`) [developer.apple.com](https://developer.apple.com/documentation/Updates/FileProvider). The macOS 26 and 26.1 release notes contain no File Provider section at all. Build against the macOS 15 API set; Tahoe brings no new provider capability.

- **(High Confidence) Recursive "Pin for Offline" has no bulk API — you must drive it item-by-item.** The only downloading primitive is `requestDownloadForItem(withIdentifier:requestedRange:)` (macOS 13+) plus `contentPolicy = .downloadEagerlyAndKeepDownloaded` on the item [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol). Eviction *is* recursive natively: `evictItem(identifier:)` on a directory "recursively evicts the directory's content" and fails atomically-ish with `nonEvictableChildren` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/evictitem(identifier:completionhandler:)).

- **(High Confidence) Finder progress, cloud badges and the download pie chart are free — you get them by returning correct metadata, not by drawing anything.** The system swaps the cloud icon for a progress indicator purely because `fetchContents` has not yet called its completion handler [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/). Aggregate throughput for the menu bar comes from `globalProgress(for: .uploading/.downloading)`, KVO-observed on the main queue [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress(for:)).

- **(Medium Confidence) The 20 MB extension memory limit is an iOS constraint, and it is developer-reported, not Apple-documented.** The forum thread's author states "on macOS it is perfect no issues anywhere… on iOS… I quickly hit the 20MB limit"; Apple's DTS engineer replied only asking for a Feedback report (FB20768616, FB21678908) and confirmed no number [developer.apple.com](https://developer.apple.com/forums/thread/804378). Design as if a limit exists anyway — stream to disk, never buffer file bodies.

- **(High Confidence) Google Drive's economics are the real capacity ceiling, not Apple's.** 1,000,000 quota units/min/project and 325,000/min/user; `files.list` costs 100 units, a download 200; 750 GB/day upload cap; 5 TB max file [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits). A naive recursive-download implementation will hit `userRateLimitExceeded` long before it hits a macOS limit.

- **(High Confidence) Google Workspace native files need a distinct code path with a hard 10 MB wall.** `files.export` is "limited to 10 MB" [developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/export), and Docs Editors files carry no `md5Checksum`, `sha256Checksum` or `headRevisionId` [developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files), so your version/conflict machinery cannot use content hashes for them.

---

## Detailed Findings

### 1. macOS FileProvider Architecture & Modern Extension Lifecycle

#### 1.1 The technology choice is settled by availability, not preference

| Approach | macOS 14 / 15 / 26 status | Dataless placeholders | Native Finder progress + badges | Sandbox / MAS | Kernel component | Verdict for this project |
|---|---|---|---|---|---|---|
| `NSFileProviderReplicatedExtension` | Supported, macOS 11.0+ [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension) | Yes — APFS dataless objects [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/) | Yes, system-provided | Yes | None | **Use this** |
| `NSFileProviderExtension` (non-replicated) | **Not available on macOS** — platforms are iOS/iPadOS/Mac Catalyst/visionOS [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderextension) | n/a | n/a | n/a | None | Unusable |
| FinderSync (`FIFinderSync`) | macOS 10.10+, still shipping [developer.apple.com](https://developer.apple.com/documentation/findersync) | No — decorates existing local files only | Overlay icons + context menu only | Yes | None | Supplement at most; cannot provide files |
| FSKit (`FSModule`) | macOS 15.4+ [developer.apple.com](https://developer.apple.com/documentation/FSKit) | No — models block/URL resources, containers, volumes | No | Yes, MAS-compatible | None | Wrong abstraction: on-disk formats, not cloud sync |
| macFUSE / FUSE-T | Out of declared scope | Emulated | No | No | Yes (macFUSE) | Excluded |

`NSFileProviderExtension`'s documentation is unambiguous: "Don't use the `NSFileProviderExtension` class in macOS. Instead, create an `NSObject` subclass that adopts the `NSFileProviderReplicatedExtension` and `NSFileProviderEnumerating` protocols" [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderextension).

<CONFLICTING_EVIDENCE>Howard Oakley (Eclectic Light Co., 30 Sep 2024) reports that macOS itself runs iCloud Drive in *both* replicated and non-replicated modes — "Optimise Mac Storage" off = replicated (eviction forbidden), on = non-replicated (eviction permitted) — and observes that "public FileProvider documentation offers only replicated mode on macOS, yet macOS exposes both," suspecting private API [eclecticlight.co](https://eclecticlight.co/2024/09/30/how-icloud-has-changed-in-sequoia-pinning-and-more/). Apple's public surface contradicts this being available to third parties. Position: third-party developers have exactly one mode. Do not architect around parity with iCloud Drive's behaviour.</CONFLICTING_EVIDENCE>

#### 1.2 Domain lifecycle

A domain is the unit that appears in the Finder sidebar and maps to one Google account. WWDC21 states it plainly: "we're going to want to tell the system that we're ready to sync. This will make an entry show up in the sidebar in Finder. We call these entries domains, and they usually correspond to a login session on your cloud server" [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/).

The lifecycle surface on `NSFileProviderManager` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager):

| Operation | API | Notes |
|---|---|---|
| Create | `add(_:completionHandler:)` | One `NSFileProviderExtension` instance per registered domain [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain) |
| Enumerate | `getDomainsWithCompletionHandler(_:)` | |
| Remove | `remove(_:mode:completionHandler:)` / `removeAllDomains` | `DomainRemovalMode` controls whether local files survive |
| Signal changes | `signalEnumerator(for:completionHandler:)` | Pass `.workingSet` for remote deltas |
| Pause / resume | `disconnect(reason:options:)` / `reconnect()` | **This is your menu-bar Pause Sync control** |
| Settle | `waitForStabilization(completionHandler:)` | |
| Wait on subtree | `waitForChanges(below:completionHandler:)` | Waits only on *children*, so it is legal inside `modifyItem` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/waitforchanges(below:completionhandler:)) |
| External volume | `checkDomainsCanBeStoredOnVolume(at:)`, `NSFileProviderDomain(displayName:userInfo:volumeURL:)` | macOS 15+ [developer.apple.com](https://developer.apple.com/documentation/Updates/FileProvider) |
| Desktop/Documents | `claimKnownFolders(_:localizedReason:)` / `releaseKnownFolders`, `supportedKnownFolders`, `NSFileProviderKnownFolderSupporting` | macOS 15+ only; `NSFileProviderKnownFolders` is `macOS 15.0` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderknownfolders) |
| Testing | `listAvailableTestingOperations()`, `run(_:)`, `domain.testingModes` | Requires `com.apple.developer.fileprovider.testing-mode`; **must be removed before TestFlight/MAS submission**, and testing mode cannot be changed after `add()` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain/testingmodes-swift.property) |

For multi-account switching, register one `NSFileProviderDomain` per Google account. Apple's guidance: "You can use domains to represent different accounts or locations" [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain).

#### 1.3 Process topology

<INFERENCE from="App Groups entitlement doc permits Mach IPC/XPC/shared memory/UNIX sockets between sandboxed processes of one team; NSFileProviderServicing exposes supportedServiceSources; NSFileProviderManager.getService(named:for:) is the reverse direction; the pending-set enumerator is extension-side only">The workable topology is four processes sharing one App Group container: (a) the host app carrying the SwiftUI `MenuBarExtra` and Settings; (b) the `fileproviderd`-hosted extension process; (c) an optional `FPUIActionExtension` for UI-bearing context-menu actions; (d) no separate XPC service is required, because `NSFileProviderServicing` already gives you a bidirectional named-service channel.</INFERENCE>

App Group mechanics on macOS differ from iOS in a way that bites: identifiers may take the `<TeamID>.<group name>` form, and "You don't need to register app groups that use this format on the Apple Developer website" [developer.apple.com](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.application-groups). That same doc confirms the IPC palette: "Mach IPC, XPC, POSIX semaphores and shared memory, and UNIX domain sockets."

Nextcloud's shipping macOS client is the strongest available real-world validation of this shape: `FileProviderExt` implements `NSFileProviderReplicatedExtension`, `FinderSyncExt` supplies overlays and context menus, `FileProviderUIExt` handles share/lock UI, and a `FileProviderXPC` component in the host discovers domains and connects to an XPC interface implementing a `ClientCommunicationProtocol` to pass credentials down [deepwiki.com](https://deepwiki.com/nextcloud/desktop/4.1-macos-integration).

**On GRDB in the App Group container:** this is sound but carries a specific hazard. SQLite across two sandboxed processes over a group container requires WAL mode plus a shared-memory `-shm` file, and both processes need write access to the *directory*, not just the file.

<INSUFFICIENT_EVIDENCE>No Apple documentation or first-party benchmark was located establishing that SQLite WAL is safe and performant across a File Provider extension process and a host app via an App Group container on macOS. Nextcloud uses XPC for control-plane messaging rather than a shared database, which is weak evidence against the shared-DB pattern for the hot path.</INSUFFICIENT_EVIDENCE>

#### 1.4 Working set and delta enumeration

The working set is a pseudo-container addressed by `NSFileProviderItemIdentifier.workingSet`, alongside `.rootContainer` and `.trashContainer` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemidentifier). The full remote-change loop, verbatim from WWDC21:

> "If there's a remote change, your server can send a push notification to the Mac. In response to that push notification, you signal the system that there are changes that need to be enumerated from a special enumerator, the `.workingSet`… A continuation token called the `syncAnchor` is used to enumerate only the new changes. This token is defined by your extension. The system keeps track of the `syncAnchor` it last enumerated to. It will call your enumerator with the `enumerateChanges(from syncAnchor:)` method… We use an APFS compare-and-swap feature which makes sure that local changes aren't lost in the process." [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/)

Map this directly onto Drive: **your `syncAnchor` is the Drive `startPageToken`/`newStartPageToken`, serialised to `Data`.** `NSFileProviderEnumerator` requires exactly four methods: `enumerateItems(for:startingAt:)`, `enumerateChanges(for:from:)`, `currentSyncAnchor(completionHandler:)`, `invalidate()` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderenumerator). The change side reports through `NSFileProviderChangeObserver`: `didUpdate(_:)`, `didDeleteItems(withIdentifiers:)`, `finishEnumeratingChanges(upTo:moreComing:)`, `finishEnumeratingWithError(_:)`, and honours `suggestedBatchSize` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderchangeobserver).

Enumeration is paginated by design: "You can return less than the full set of items, and the system will pick up enumerating from where it left off" [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/). Use this — it maps 1:1 onto Drive's `nextPageToken` and is your defence against memory pressure.

When your saved token becomes unusable, return `NSFileProviderError.syncAnchorExpired` or `.pageExpired` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidererror) and let the system re-enumerate from scratch.

---

### 2. On-Demand Materialization, Eviction & Recursive Directory Downloading

#### 2.1 The dataless/materialized model

Apple's definition: "A dataless copy just stores the information needed to display the item in the UI, while a materialized copy includes the item's content… For a dataless folder, the system knows the folder exists, but it hasn't enumerated its content yet" [developer.apple.com](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension). The kernel mechanism: "dataless objects are fully transparent to processes who happen upon them unprepared. Reads trigger downloads, and files lose their dataless property before the reads are allowed to resume" [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/).

`fetchContents(for:version:request:completionHandler:)` carries three contract terms that are easy to violate and hard to debug [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension/fetchcontents(for:version:request:completionhandler:)):

1. **Same-volume requirement.** "The URL you pass to the completion handler must be on the same volume as the URL returned by the file provider manager's `temporaryDirectoryURL()` method, so that the system can clone it." Writing your download to `NSTemporaryDirectory()` will work on a single-volume Mac and fail on an external-volume domain.
2. **Version fidelity.** "If the `requestedVersion` parameter is not `nil`, you must return the specified version of the item, or return an error… the `contentVersion` of the `NSFileProviderItem` passed to the completion handler must match the version you return."
3. **Error semantics are not uniform.** `noSuchItem` causes the system to delete the local copy (and re-import via `createItem` if there are local changes). `notAuthenticated` / `serverUnreachable` produce a user alert and stop retrying until re-triggered. "The system considers any other errors to be transient, and automatically retries."

On the upload side, WWDC21 describes `createItem`'s inputs precisely: "The system will also hand you a set of fields that are of interest on the item… If the content field is set, the system will pass you a file URL with the contents. Items that describe folders or symlinks will not have contents" [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/). And on `modifyItem`: "If the contents of the file have changed, the system will hand you a **clone** of the changed file so you can upload a consistent version even in the event of further changes."

A high-value, non-obvious gotcha from the Apple forums: `createItem`'s completion handler takes a boolean for whether the system should fetch content from remote — returning `false` prevents a redundant `fetchContents()` immediately after upload [developer.apple.com](https://developer.apple.com/forums/thread/743408).

#### 2.2 Recursive "Make Available Offline"

There is no `downloadDirectory` API. The available primitives:

| Primitive | Availability | Semantics |
|---|---|---|
| `requestDownloadForItem(withIdentifier:requestedRange:)` | macOS 13.0+ [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/requestdownloadforitem(withidentifier:requestedrange:completionhandler:)) | Single item, optional byte range |
| `NSFileProviderContentPolicy.downloadEagerlyAndKeepDownloaded` | macOS 13.0+ [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidercontentpolicy) | Declarative per-item; also `.downloadLazily`, `.downloadLazilyAndEvictOnRemoteUpdate`, `.inherited` |
| `requestModification(of:forItemWithIdentifier:options:)` | macOS 13.0+ [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/requestmodification(of:foritemwithidentifier:options:completionhandler:)) | Ask the system to re-push specific fields |

**The recommended implementation is `.inherited` plus a persisted pin set, not a download loop.** `NSFileProviderContentPolicy.inherited` means a child adopts its parent's policy; mark the folder `.downloadEagerlyAndKeepDownloaded`, mark descendants `.inherited`, persist the pin in your own database, and let the system drive materialization at its own pace. <INFERENCE from="contentPolicy is a per-item property with an .inherited case; the system materializes working-set content in the background per Apple's synchronizing guide; enumeration is paginated with system-chosen batch sizes">This inverts control: you never own a recursion, so you cannot starve a thread pool or blow memory on a deep hierarchy. A manual walk would have to hold the frontier in memory and would issue `files.list` calls (100 quota units each) faster than Drive's per-user budget permits.</INFERENCE>

If you must drive it manually — for progress reporting granularity, say — the shape that survives contact with reality is a bounded work queue persisted to SQLite (so it resumes across extension restarts), a concurrency cap in the 4–8 range, breadth-first traversal, and `Task` bridging around the completion-handler API. Claudio Cambra notes the API "still largely relies on completion handlers rather than async/await… so Tasks are recommended for bridging" [claudiocambra.com](https://claudiocambra.com/posts/build-file-provider-sync/).

Corroborating the pin-set-in-your-own-database recommendation: Apple's own pinning implementation stores state in a `com.apple.fileprovider.pinned` extended attribute and, per Oakley, "Apple doesn't currently document any file attribute or other means for telling whether a file is pinned," with the consequence that "keeping track of pinned files and the space they occupy is currently not possible" without an exhaustive xattr scan [eclecticlight.co](https://eclecticlight.co/2024/09/30/how-icloud-has-changed-in-sequoia-pinning-and-more/). Do not repeat that mistake; keep the authoritative pin set queryable.

Two further observed defects in Apple's own shipping pin feature, worth designing around: a **10-item selection cap** — "if you select more than 10 items in the Finder, the pinning option isn't available in the menu" — and automatic download of evicted items before pinning [eclecticlight.co](https://eclecticlight.co/2024/09/30/how-icloud-has-changed-in-sequoia-pinning-and-more/).

#### 2.3 Eviction

Automatic eviction is not yours to manage: "The system will evict local files automatically and without involving your file provider extension when there is an urgent need for disk space… The system will evict the minimum set of least recently used files necessary" [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/). The governing rule for what is evictable: "The system will only evict a file that you report as uploaded so that it can be downloaded again." Report `isUploaded` honestly or the system's purgeable-space accounting silently breaks.

Explicit eviction via `evictItem(identifier:)` is recursive on directories and has a well-specified failure taxonomy [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/evictitem(identifier:completionhandler:)):

| Error | Cause |
|---|---|
| `NSFileWriteNoPermissionError` | Item has local changes |
| `unsyncedEdits` | Non-uploaded changes |
| `nonEvictable` | User marked item non-evictable |
| `nonEvictableChildren` | Descendant blocked it; offenders listed in `underlyingErrors` |
| `EBUSY` | Open file descriptors |
| `EMLINK` | Too many hardlinks |

Note the partial-failure semantics: "If the system encounters a nonevictable child, eviction stops immediately… The system may have evicted other materialized items, based on the traversal order." Your "Free Up Space" UI must report partial success, not a boolean.

#### 2.4 Google Workspace proprietary files

`application/vnd.google-apps.document|spreadsheet|presentation|drawing|script|video` files are not blobs, and three properties break the standard path simultaneously: they have no `md5Checksum` ("only applicable to files with binary content"), no `sha256Checksum` (excluded for "Docs Editors or shortcut files"), and no `headRevisionId` ("currently only available for files with binary content") [developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files).

| Strategy | Mechanism | Round-trip editable | Size limit | Assessment |
|---|---|---|---|---|
| **Web shortcut** (`.gdoc`-style) | Write a small JSON/plist stub containing `webViewLink`; double-click opens browser | No | None | **Recommended default.** Matches Google Drive for desktop's own behaviour; zero conflict surface |
| **Export snapshot** | `files.export` → `.docx`/`.xlsx`/`.pptx` | No (upload creates a *new* file) | **"the exported content is limited to 10 MB"** [developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/export) | Offline-read only; must be marked read-only or users will lose edits |
| **Export + re-import** | Export, edit, upload with Docs MIME to trigger conversion | Lossy | 10 MB export | Not advisable — Drive "attempts to automatically detect" MIME and conversion is lossy [developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files) |

Available export targets, verbatim [developers.google.com](https://developers.google.com/workspace/drive/api/guides/ref-export-formats): Docs → `.docx`, `.odt`, `.rtf`, `.pdf`, `.txt`, zipped HTML, `.epub`, **`.md`**; Sheets → `.xlsx`, `.ods`, `.pdf`, zipped HTML, `.csv` ("first-sheet only"), `.tsv` (first-sheet only); Slides → `.pptx`, `.odp`, `.pdf`, `.txt`, `.jpg`/`.png`/`.svg` (first slide only). Query what a given user can export with `about.get` and `fields=exportFormats`.

Also handle `application/vnd.google-apps.shortcut` — `shortcutDetails.targetId` is settable only at create time, and `targetMimeType` is "a snapshot at creation," so a shortcut's target type can go stale [developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files). Map these to `symlinkTargetPath` on `NSFileProviderItemProtocol` where the target is in-domain.

---

### 3. Finder Native UI Integration, Badges, Progress & Status

#### 3.1 Progress: you get it by doing nothing

The pie chart is a side effect of the fetch contract. From the WWDC21 demo, with a breakpoint held inside `fetchContents`: "Note how in the Finder window, the cloud icon has been replaced by a progress indicator. The system has a consistent view of the download status. Of course, since we are actually blocked in the debugger rather than busy downloading, the progress isn't updating" [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/).

To make the bar *move*, return a live `Progress` from `fetchContents` — "An item that tracks your extension's progress. The system automatically calls `cancel()` on the progress object when an error occurs, or when the system or user cancels the download" [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension/fetchcontents(for:version:request:completionhandler:)). Wire `URLSessionDownloadTask.progress` into it directly; that also satisfies the streaming requirement.

Per-item state in Finder comes from the item protocol's *Monitoring File Transfers* group: `isUploading`, `isUploaded`, `uploadingError`, `isDownloading`, `isDownloaded`, `downloadingError`, plus `isMostRecentVersionDownloaded` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol).

Aggregate progress for the menu bar: `globalProgress(for:)` accepts only `.uploading` and `.downloading`, "provides the number of items to upload or download, the number of bytes already transferred, and the total number of bytes," resets its grand total to 0 when idle, and critically — "The system updates the progress instance on the main queue. You must retain the progress item, and observe its changes through key-value observing" [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress(for:)). Not retaining it is the classic cause of a menu-bar readout that never updates.

#### 3.2 Badges and decorations

`NSFileProviderItemDecorating` requires two halves: implement `decorations` on your item, and declare an `NSFileProviderDecorations` array under `NSExtension` in the extension's `Info.plist` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemdecorating). Keys, verbatim:

| Key | Meaning |
|---|---|
| `Identifier` | The decoration's identifier (convention: `$(PRODUCT_BUNDLE_IDENTIFIER).hasComments`) |
| `BadgeImageType` | "A UTI for the item's badge. To define the badge, create a new UTI that conforms to `com.apple.icon-decoration.badge` and set its icon." |
| `Category` | `Badge` (over icon), `Sharing` (below icon), `FolderBadge` (embossed, folders only) |
| `LocalizedTitle` | `NSStringFormat` + `NSStringFormatValues` referencing `item.userInfo.*` keys |

"It only displays the first `Badge` image" — and likewise for `Sharing` and `FolderBadge`. You get **one badge per category**, so a syncing/synced/cloud-only/error state machine must resolve to a single winning decoration per item. Note that cloud-only and downloading states are already drawn by the system from `isDownloaded`/`isDownloading`; reserve your custom badge budget for states the system does not model — shared-by-others, conflict, quota-error.

WWDC21 confirms the artwork route: "You provide custom artwork for the decorations via a UTType declared in your app" [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/).

#### 3.3 Context menu actions

Two mechanisms, and the choice is determined by whether you need UI:

| Need | Mechanism | Target |
|---|---|---|
| Fire-and-forget ("Evict", "Keep Downloaded", "Copy Google Drive Link") | `NSFileProviderCustomAction.performAction(identifier:onItemsWithIdentifiers:completionHandler:)` — "your extension performs the action without presenting any additional UI elements" [developer.apple.com](https://developer.apple.com/documentation/fileproviderui/adding-actions-to-the-context-menu) | The File Provider extension itself, macOS 11+ |
| UI-bearing ("Share…", conflict resolution) | `FPUIActionExtensionViewController` → `prepare(forAction:itemIdentifiers:)` → `completeRequest()` / `cancelRequest(withError:)` | Separate FileProviderUI extension |

Both are declared identically in `Info.plist` under `NSExtensionFileProviderActions`, with `NSExtensionFileProviderActionIdentifier`, `NSExtensionFileProviderActionName` (localizable) and `NSExtensionFileProviderActionActivationRule` [developer.apple.com](https://developer.apple.com/documentation/fileproviderui/adding-actions-to-the-context-menu). The activation rule is an `NSPredicate` format string evaluated against a dictionary with a single `fileproviderItems` key:

```
SUBQUERY( fileproviderItems, $fileproviderItem, $fileproviderItem.userInfo.rank != nil ).@count > 0
```

Two rules that cost people days: **"Your action must have a predicate or the system won't display it in the action menu. To always show an action, use `TRUEPREDICATE`,"** and predicates may test `userInfo` keys, e.g. `$fileproviderItem.userInfo."com.example.testBit" == YES` [developer.apple.com](https://developer.apple.com/documentation/fileproviderui/adding-actions-to-the-context-menu). That `userInfo` hook is how you express "Keep Downloaded" vs "Free Up Space" as two mutually-exclusive menu items driven off your own pin state.

WWDC21 adds a third integration point not in the docs above: **pre-flight alerts** — "allow you to warn the user before they take an action which may have unintended consequences. The alert UI and the criteria to activate the alert are configured in the Info.plist as well" [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/). Use this for "this will download 40 GB."

#### 3.4 Thumbnails, QuickLook and Spotlight

`NSFileProviderThumbnailing` is a single method, `fetchThumbnails(for:requestedSize:perThumbnailCompletionHandler:completionHandler:)`, adopted "if your File Provider extension supports downloading thumbnails from the remote storage" [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderthumbnailing). Map it onto Drive's `thumbnailLink` rather than downloading and rendering — the per-thumbnail completion handler is designed for exactly this streaming-batch shape, and rendering locally would force materialization of dataless files.

<MISSING_DATA>No authoritative Apple documentation was located specifying how Spotlight indexes File Provider domain contents — whether dataless items are indexed from enumerated metadata alone, whether `CSSearchableItem` participation is required, or what the extension's obligations are. The macOS 26 release notes mention only that a later update "optimizes the Spotlight index in preparation for macOS 27," with no File Provider specifics. Resolving this needs a targeted test: populate a domain with dataless items and query `mdfind` against the domain path.</MISSING_DATA>

<MISSING_DATA>No documentation was located on QuickLook behaviour for dataless items — specifically whether QuickLook triggers full materialization (which would make browsing a folder in column view download everything) or consumes the thumbnail path. This is a first-order UX and bandwidth question and needs empirical measurement.</MISSING_DATA>

---

### 4. Menu Bar Companion App & Sync Status Monitoring

#### 4.1 The extension already computes your sync queue — do not rebuild it

`NSFileProviderPendingSetEnumerator` (macOS 11.3+) is the live sync queue, with precisely specified membership [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderpendingsetenumerator). Items appear when all three hold: "The system observed a change, either on disk or in the working set"; "The change occurred **more than one second ago**"; "The File Provider extension hasn't yet synced the change."

The exclusion is the important part: **"A new file in the local storage won't appear in the pending set, even if the upload to the remote storage takes several minutes to complete."** So the pending set is a *stuck-work* view, not a *work-in-progress* view. A menu bar UI built only on it will show an empty queue during a large upload. Combine it with `globalProgress(for:)` for in-flight bytes and your own database for queued-but-not-started work. The enumerator exposes `domainVersion`, `refreshInterval` and `isMaximumSizeReached` — respect the last one or your UI will claim a complete picture it does not have.

Symmetrically, `enumeratorForMaterializedItems()` inverts the usual direction: "the File Provider extension calls this method to request an enumerator from the system. The system then creates the enumerator and uses it to pass the list of items currently stored on disk back to the File Provider extension" [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/enumeratorformaterializeditems()). This is how you compute local cache size for a storage-usage graph, and how you reconcile your pin set against reality.

Change notifications: `pendingItemsDidChange(completionHandler:)` and `materializedItemsDidChange(completionHandler:)` on the extension [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension), plus a posted `NSFileProviderPendingSetDidChange` notification [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderpendingsetenumerator).

#### 4.2 IPC selection

| Mechanism | Direction | Payload | Latency class | Fit |
|---|---|---|---|---|
| `NSFileProviderManager.getService(named:for:)` ← `NSFileProviderServicing.supportedServiceSources(for:)` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderservicing) | Host ⇄ extension, per-domain | Arbitrary XPC proxy | Sub-ms | **Primary control plane**: credentials, pause/resume, pin commands |
| `globalProgress(for:)` KVO [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress(for:)) | System → host | Byte/item counts | Main-queue updates | **Throughput readout** |
| Darwin notifications (`CFNotificationCenter`) | Either | None (signal only) | Sub-ms | Cheap "something changed, go read" wake-up |
| App Group shared SQLite (GRDB) | Either | Arbitrary | Disk-bound | **Cold state**: pin set, error log, per-file history |
| App Group shared memory / UNIX sockets [developer.apple.com](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.application-groups) | Either | Arbitrary | Sub-ms | Unnecessary given XPC |

**Recommendation: XPC via `NSFileProviderServicing` for commands, Darwin notification + shared SQLite for state fan-out, `globalProgress` KVO for throughput.** This is what Nextcloud ships — its host discovers domains, connects to an XPC interface, authenticates domains by passing credentials from its account manager, and "tracks unreachable domains for retry/error handling" [deepwiki.com](https://deepwiki.com/nextcloud/desktop/4.1-macos-integration). That reachability tracking is not incidental: the extension is launched on demand by `fileproviderd` and may not be running when your menu bar app wants to talk to it, so every XPC call needs a timeout and a not-running path.

**Pause/resume should not be a custom XPC command.** Use `NSFileProviderManager.disconnect(reason:options:)` and `reconnect()` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager) — the system then shows the reason string in Finder and stops issuing requests, rather than your extension refusing them and generating error state.

**Multi-account switching** is domain add/remove, not app state: one `NSFileProviderDomain` per Google account, each with its own sidebar entry [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain).

**Storage quota** comes from Drive's `about.get` (`storageQuota`), not from FileProvider. Cache it; `about.get` is a Read at 5 quota units [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits).

<MISSING_DATA>No published benchmark was located for `MenuBarExtra` idle CPU/memory versus a hand-rolled `NSStatusItem` on macOS 14–26. `MenuBarExtra` with `.menuBarExtraStyle(.window)` is the higher-fidelity route for progress bars and lists; `NSStatusItem` remains necessary for custom drawing in the status item itself. Choose empirically under Instruments with a 10k-item pending set.</MISSING_DATA>

---

### 5. Google Drive API v3 Integration & Sync Engine

#### 5.1 OAuth 2.0

| Parameter | Google's stated position | Source |
|---|---|---|
| Flow | Authorization code; "installed apps must open the system browser and supply a local redirect URI" | [developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app) |
| PKCE | **"Recommended"**, not required. `code_challenge` and `code_challenge_method` both marked Recommended | [developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app) |
| Verifier | "high-entropy cryptographic random string" of 43–128 characters | [developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app) |
| Challenge method | S256 recommended — "the Base64URL (with no padding) encoded SHA256 hash of the code verifier". **Defaults to `plain` if omitted** | [developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app) |
| Redirect | Loopback `http://127.0.0.1:port` or `http://[::1]:port`, "Desktop app" client type; "this is the recommended mechanism". Using `localhost` "may cause issues with client firewalls" | [developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app) |
| Custom URI scheme | "Custom URI schemes are no longer supported due to the risk of app impersonation" | [developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app) |
| Client secret | "Optional" on token exchange; installed apps "cannot keep secrets" | [developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app) |
| OOB flow | "no longer supported"; surfaces as `redirect_uri_mismatch` | [developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app) |
| Refresh tokens | "always returned for installed applications"; valid until revoked or expired; per-client/per-user issuance limits — exceeding them means "older refresh tokens will stop working" | [developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app) |

Use S256 explicitly. The `plain` default is a real trap.

**Keychain sharing:** the extension and the host both need the token, so a shared keychain access group is required. App Groups "allow multiple apps produced by a single development team to access shared containers and keychain access groups" [developer.apple.com](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.application-groups). Store the refresh token with `kSecAttrAccessibleAfterFirstUnlock`; the extension can be launched by `fileproviderd` before the user interacts with the app, so `WhenUnlockedThisDeviceOnly` will fail intermittently in ways that look like auth bugs.

#### 5.2 Delta sync

The mapping onto `syncAnchor` is direct [developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-changes):

- `changes.getStartPageToken` → initial `syncAnchor`.
- `changes.list` returns items "in chronological order (the oldest changes appear first)."
- "If the `nextPageToken` is listed, it can be used to gather the next page of changes." → keep paginating, call `finishEnumeratingChanges(upTo:moreComing: true)`.
- "If it's not listed, the client application should store the `newStartPageToken`" → this becomes your next `syncAnchor`, emitted with `moreComing: false`.
- `includeRemoved` and `restrictToMyDrive` gate removed/shared items.

`changes.watch` gives you the push trigger but nothing else: "Notifications don't contain details about the changes. Instead, they indicate that new changes are available" [developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-changes). Bodies are literally empty — "the HTTP request body is empty, i.e., `Content-Length: 0`" — and "Push notifications don't contain resource metadata, content, or directory paths" [developers.google.com](https://developers.google.com/workspace/drive/api/guides/push).

**Webhooks are the wrong architecture for a desktop client, and this is the single biggest design constraint in section 5.** `changes.watch` requires `type: web_hook` and an `address` that "must use HTTPS," with "a valid SSL certificate installed on your web server" — self-signed, untrusted, revoked, or hostname-mismatched certificates are rejected [developers.google.com](https://developers.google.com/workspace/drive/api/guides/push). <INFERENCE from="watch requires a publicly-resolvable HTTPS endpoint with a CA-issued certificate; a Mac client has no such endpoint; channels expire in ≤7 days for changes with no renewal API">A desktop app cannot receive Drive push notifications directly. Your options are (a) polling `changes.list`, or (b) operating a server-side relay that holds the watch channels and pushes to clients over your own transport (APNs or a WebSocket). Option (b) converts a client-only product into one with server infrastructure, per-user channel bookkeeping, and a recurring operational cost.</INFERENCE>

Channel parameters if you do build the relay [developers.google.com](https://developers.google.com/workspace/drive/api/guides/push): `id` max 64 characters, `token` max 256; expiration capped at "86400 seconds (1 day)… for the `files` resource and 604800 seconds (1 week) for `changes`," defaulting to 3600 seconds; **"Currently, there's no automatic way to renew a notification channel"** — you must re-`watch` with a fresh `id` before expiry and tolerate an overlap window with both channels live. Acknowledge with 200/201/202/204/102; return 500/502/503/504 to get retried with backoff.

Polling fallback economics: `changes.list` is a List at 100 quota units against a 325,000 units/min/user budget [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits). <INFERENCE from="325,000 units/min/user ÷ 100 units per changes.list">A single user could in principle poll ~3,250 times per minute before hitting the per-user ceiling, so polling at 15–60s intervals is quota-trivial per user; the constraint is the 1,000,000 units/min *project* ceiling shared across your entire installed base, which caps you at ~10,000 concurrent 1-minute pollers before you need per-user backoff.</INFERENCE>

#### 5.3 Rate limits and backoff

| Quota | Limit | Source |
|---|---|---|
| Per minute per project | 1,000,000 units | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits) |
| Per minute per user per project | 325,000 units | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits) |
| Per day per project | 1 TB | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits) |
| Daily billing threshold | 400,000,000 units — "You cannot request an increase on this daily threshold limit" | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits) |
| Read (`files.get`) | 5 units | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits) |
| List (`files.list`) | 100 units | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits) |
| Download | 200 units | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits) |
| Edit (`files.update`) | 50 units | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits) |
| Daily upload | 750 GB across My Drive + shared drives, copies included; exceeding blocks uploads for 24 hours | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits) |
| Max file | 5 TB — "only the first file that breaks the limit completes uploading" | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits) |
| Max copy | 750 GB | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits) |

Backoff, verbatim: quota exhaustion returns `403: User rate limit exceeded`; backend checks may return `429: Rate limit exceeded`; the prescribed formula is `min(((2^n)+random_number_milliseconds), maximum_backoff)` with the random component ≤1,000 ms "recalculated each retry to prevent synchronized waves of client requests," and `maximum_backoff` "typically 32 or 64 seconds" [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits).

A commercial note buried in that page: "charges for exceeding limits are planned for later in 2026," and "projects created on/after May 1, 2026 get the new [quotas]" while projects active Nov 2025–Apr 2026 keep prior quotas [developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits). A project registered today inherits the new regime.

#### 5.4 Upload and download mechanics

| Threshold | Rule | Source |
|---|---|---|
| ≤5 MB, no metadata | `uploadType=media` | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-uploads) |
| ≤5 MB, with metadata | `uploadType=multipart` | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-uploads) |
| >5 MB or flaky network | `uploadType=resumable` — "a good default… costing one additional HTTP request per upload" | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-uploads) |
| Chunk size | "Create chunks in multiples of 256 KB (256 x 1024 bytes) in size, except for the final chunk" | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-uploads) |
| Session URI | "expires after one week" and "after one week of inactivity" | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-uploads) |
| Resume probe | Empty `PUT`, `Content-Range: */TOTAL` (or `*/*`) | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-uploads) |
| Resume response | `308 Resume Incomplete` → read `Range`; "a `Range` header of `bytes=0-42` indicates that the first 43 bytes of the file were received"; absent `Range` = zero bytes received; `404` = session expired, restart | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-uploads) |
| Error policy | Retry/resume on 5xx; retry on 403 rate limit; **any 4xx during a resumable session means restart the whole upload** | [developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-uploads) |

Use `URLSessionUploadTask`/`URLSessionDownloadTask` with file-backed bodies throughout. This is both the memory-safety requirement and the WWDC 2017 recommendation, "since they avoid memory allocations" [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/).

**Version identity mapping:** `NSFileProviderItemVersion` splits content from metadata, which maps cleanly onto Drive. Use `headRevisionId` (or `md5Checksum`) as `contentVersion` and `version` — "a monotonically increasing version number for the file… captures every server-side change" [developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files) — as `metadataVersion`. For Docs Editors files neither `headRevisionId` nor a checksum exists, so `version` plus `modifiedTime` is all you have.

**Persistent identifiers:** use Drive `fileId`, never paths. The forum-documented failure is exact: "the API requires persistent identifiers for every item, and using URLs breaks down as soon as items move" [developer.apple.com](https://developer.apple.com/forums/thread/713615). Nextcloud solves this with server-side file IDs [deepwiki.com](https://deepwiki.com/nextcloud/desktop/4.1-macos-integration); Drive's `fileId` is stable and gives you the same property for free.

**A Drive-specific structural hazard:** Drive files can have multiple parents historically and shortcuts today, while FileProvider's model is a strict tree rooted at `.rootContainer` with one `parentItemIdentifier` per item [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol). Pick a canonical parent deterministically and surface the rest as symlinks, or the local tree will oscillate under enumeration.

#### 5.5 Conflict resolution

The system does the hard part. From WWDC21 on `modifyItem`: "The completion handler also takes the final state of the item as a parameter. Updating an item in the cloud may change its state, for example, if it conflicts with a remote change. Since you pass the final state back, the system is able to update the local state of the item to match the truth in the cloud" [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/).

The available signalling vocabulary is `NSFileProviderError.localVersionConflictingWithServer`, `versionNoLongerAvailable`, `filenameCollision`, `deletionRejected`, `insufficientQuota`, `cannotSynchronize`, `excludedFromSync` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidererror), with `signalErrorResolved(_:)` to clear them [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager).

Practical strategy: server-wins-with-preservation. On `modifyItem` where the base version no longer matches Drive's `headRevisionId`, upload the local content as a **new** Drive file named `<name> (conflicted copy <date>).ext`, return the server's item as the final state for the original identifier, and surface the conflict in the menu bar. Never silently overwrite. `md5Checksum` comparison lets you suppress the false conflicts that atomic saves generate — where content is byte-identical and only mtime moved.

A framework-level constraint worth knowing before you design naming: collision checks are case-insensitive even on case-sensitive APFS volumes created via `NSFileProviderDomain(displayName:userInfo:volumeURL:)` [developer.apple.com](https://developer.apple.com/forums/thread/713615). Drive is case-*sensitive* and permits two files named `Report.pdf` and `report.pdf` in one folder. You must detect and disambiguate these yourself or the system will report `filenameCollision`.

---

### 6. macOS Tahoe / Modern macOS Edge Cases, Performance & Security

#### 6.1 Entitlements checklist

| Entitlement | Target(s) | Note |
|---|---|---|
| `com.apple.security.app-sandbox` | App + all extensions | Required for MAS |
| `com.apple.security.network.client` | App + FP extension | |
| `com.apple.security.application-groups` | App + all extensions | macOS permits `<TeamID>.<group name>` with no portal registration [developer.apple.com](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.application-groups) |
| `keychain-access-groups` | App + FP extension | Shared refresh token |
| `com.apple.developer.fileprovider.testing-mode` | Dev builds only | "You can only use this entitlement during testing and development… you must remove it before you submit your app to TestFlight or the Mac App Store" [developer.apple.com](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.fileprovider.testing-mode). macOS 11.3+ |

Testing mode has a lifecycle trap: "The system registers the domain's testing mode when you add the domain… You can't change the test mode after you add the domain" [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain/testingmodes-swift.property). Switching modes means removing and re-adding the domain, which resets local state.

Also available and worth wiring into a "Report a Problem" flow: `requestDiagnosticCollection(for:errorReason:completionHandler:)` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager), plus Apple's downloadable File Provider logging `.mobileconfig` profile [developer.apple.com](https://developer.apple.com/documentation/Updates/FileProvider).

#### 6.2 Atomic saves and extended attributes

This is handled for you, and the guidance is to not fight it. WWDC21: "The system detects when local items have changed and calls a `modifyItem` method on your extension, passing in the exact set of fields that have changed. It aggregates low-level events into events that are meaningful for sync. **For example, the kernel detects safe saves and remaps your item identifiers to the new file IDs transparently.** The system will also zip package files for you if you request and present you with consistent package-level changes" [developer.apple.com](https://developer.apple.com/videos/play/wwdc2021/10182/).

So TextEdit/Office/Xcode write-to-temp-then-rename does *not* surface as delete+create. Do not implement heuristic rename detection; it will fight the framework.

Extended attributes ride on `NSFileProviderItemProtocol.extendedAttributes`, alongside `fileSystemFlags`, `tagData`, `userInfo`, `favoriteRank` and `typeAndCreator` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol). Drive has no xattr concept; persist them in your own database keyed by `fileId`, or in Drive `appProperties` if cross-device fidelity matters. Finder tags (`tagData`) are the ones users will notice losing.

#### 6.3 Memory and performance

<CONFLICTING_EVIDENCE>The widely-cited 20 MB File Provider extension memory limit is **developer-reported and iOS-scoped**, not Apple-documented. The originating thread states "on macOS is is perfect no issues anywhere. on iOS it works for small datasets or if I do read only operations" and reports OOM on enumerating "a couple thousand files" while ~100 works. Apple's DTS Engineer (Ziqiao Chen, WWDR) replied in Oct '25 asking only for a Feedback report and neither confirmed the number nor commented on macOS [developer.apple.com](https://developer.apple.com/forums/thread/804378). A separate Network Extension thread reports `/System/Library/LaunchDaemons/com.apple.jetsamproperties.Mac.plist` showing `ActiveHardMemoryLimit`/`InactiveHardMemoryLimit` of `-1` on macOS, with Apple DTS explicitly warning that the file's location and format are not API [developer.apple.com](https://developer.apple.com/forums/thread/682778). Position: there is no documented macOS memory limit, and no basis for asserting the absence of one either.</CONFLICTING_EVIDENCE>

Design as though a limit exists regardless — the cost is near zero and the failure mode is an unattributable extension crash:

- Never hold file bodies in memory. `URLSessionDownloadTask`/`UploadTask` write to disk; return their `Progress` from `fetchContents`.
- Paginate every enumeration and honour `NSFileProviderChangeObserver.suggestedBatchSize` [developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderchangeobserver). This aligns with Drive's own `pageToken` loop, so it costs nothing architecturally.
- Where you must read a local file, memory-map it — Apple DTS recommends `NSDataReadingMappedAlways` on the grounds that "storage-backed mapped files don't count toward process memory usage as long as the file isn't modified after opening" [developer.apple.com](https://developer.apple.com/forums/thread/804378).
- Keep durable state in SQLite, not in RAM. `invalidate()` can be called at any time and the extension is relaunched on demand.

Enforcement is against **resident pages**, not Instruments' allocation view — one developer found "Instruments' Allocations/Leaks showed a steady 6 MB with no leak, yet rpages kept climbing" [developer.apple.com](https://developer.apple.com/forums/thread/804378). Profile with `footprint`/Activity Monitor, not Instruments alone.

<MISSING_DATA>No published throughput benchmarks were located for macOS File Provider extensions — enumeration rate (items/sec), sustained download throughput through `fetchContents`, or `fileproviderd` overhead at 100k+ item domains. Vendors do not publish these and Apple provides none. This must be measured on your own corpus before committing to a materialization strategy.</MISSING_DATA>

#### 6.4 macOS 26 Tahoe specifics

Apple's *File Provider updates* page ends at June 2024 [developer.apple.com](https://developer.apple.com/documentation/Updates/FileProvider), and the macOS 26 and 26.1 release notes contain no File Provider section — only Finder entries about Dark Mode icons and tinted folder colours, plus a known issue where "Users who enable path bar or status bar in Finder and use list view might be unable to access the last item in the list" [developer.apple.com](https://developer.apple.com/documentation/macos-release-notes/macos-26-release-notes). <INFERENCE from="the Updates page has no post-June-2024 entry and the 26.x release notes have no File Provider section">macOS 26 introduced no notable File Provider API surface. Target the macOS 15 API set; Tahoe compatibility is a UI-and-testing exercise (Liquid Glass, transparent menu bar) rather than a framework migration.</INFERENCE>

One genuinely relevant Tahoe-adjacent finding: with iCloud Drive's Desktop & Documents sync on, `fileproviderd` has been observed silently reverting shell filesystem operations (`mv`, `rm`, `git mv`) seconds after they appear to complete [github.com](https://github.com/anthropics/claude-code/issues/47241). Treat this as a warning about your own provider: a second File Provider domain overlapping user directories creates the same class of race, which is a strong argument for keeping `claimKnownFolders` off by default and opt-in.

---

## Evidence Table

| Claim | Primary Source | Publication Date | Evidence Type | URL |
|---|---|---|---|---|
| `NSFileProviderExtension` must not be used on macOS; replicated protocol is the macOS path | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official API reference | https://developer.apple.com/documentation/fileprovider/nsfileproviderextension |
| Replicated extension requires `NSFileProviderReplicatedExtension` + `NSFileProviderEnumerating` | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official API collection | https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension |
| Dataless vs materialized definitions; system materializes working set in background | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official guide | https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension |
| Working-set/syncAnchor flow; kernel remaps safe saves; eviction only for uploaded files; icon→progress in Finder | Apple, WWDC21 session 10182 (Johannes Fortmann) | June 2021 | Official conference session transcript | https://developer.apple.com/videos/play/wwdc2021/10182/ |
| `evictItem` recursive on directories; `nonEvictableChildren`, `unsyncedEdits`, `EBUSY`, `EMLINK` errors; partial eviction possible | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official API reference | https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/evictitem(identifier:completionhandler:) |
| `fetchContents` same-volume requirement; version-match contract; error semantics | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official API reference | https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension/fetchcontents(for:version:request:completionhandler:) |
| `NSFileProviderDecorations` Info.plist schema; `com.apple.icon-decoration.badge`; one badge per category | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official API reference | https://developer.apple.com/documentation/fileprovider/nsfileprovideritemdecorating |
| `NSExtensionFileProviderActions` keys; predicate required or action hidden; `TRUEPREDICATE` | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official guide | https://developer.apple.com/documentation/fileproviderui/adding-actions-to-the-context-menu |
| `globalProgress(for:)` accepts only uploading/downloading; main-queue KVO; must retain | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official API reference | https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress(for:) |
| Pending set: >1s old, excludes new local files even during multi-minute uploads; `isMaximumSizeReached` | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official API reference | https://developer.apple.com/documentation/fileprovider/nsfileproviderpendingsetenumerator |
| `NSFileProviderContentPolicy` cases incl. `.downloadEagerlyAndKeepDownloaded`, `.inherited`; macOS 13+ | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official API reference | https://developer.apple.com/documentation/fileprovider/nsfileprovidercontentpolicy |
| Testing-mode entitlement must be removed before TestFlight/MAS; mode fixed at `add()` | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official API reference | https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain/testingmodes-swift.property |
| App Groups permit `<TeamID>.<group>` on macOS without portal registration; enable XPC/shared memory IPC | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official entitlement reference | https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.application-groups |
| FileProvider API additions end at June 2024 (known folders, external volumes) | Apple, *File Provider updates* | June 2024 (latest entry) | Official changelog | https://developer.apple.com/documentation/Updates/FileProvider |
| macOS Tahoe is version 26; no File Provider section in release notes | Apple, macOS Tahoe 26 Release Notes | 2025 | Official release notes | https://developer.apple.com/documentation/macos-release-notes/macos-26-release-notes |
| FSKit targets volume formats (`FSVolume`, `FSContainer`), macOS 15.4+ | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official framework reference | https://developer.apple.com/documentation/FSKit |
| FinderSync modifies Finder UI only; for status/overlays | Apple Developer Documentation | Retrieved 14 Aug 2026 | Official framework reference | https://developer.apple.com/documentation/findersync |
| 20 MB FPE limit is iOS-only and developer-reported; DTS did not confirm; FB20768616 / FB21678908 | Apple Developer Forums (HelloBlaine; DTS Engineer Ziqiao Chen; SpaceSquirrel) | Oct 2025 – Jan 2026 | Developer forum + Apple staff reply | https://developer.apple.com/forums/thread/804378 |
| Path-based identifiers break on move; case-insensitive collision check on case-sensitive volumes | Apple Developer Forums | 2022– | Developer forum | https://developer.apple.com/forums/thread/713615 |
| `createItem` completion boolean suppresses redundant `fetchContents` | Apple Developer Forums | 2024 | Developer forum | https://developer.apple.com/forums/thread/743408 |
| Nextcloud ships FileProviderExt/FinderSyncExt/FileProviderUIExt + XPC `ClientCommunicationProtocol` | nextcloud/desktop (via DeepWiki index) | Retrieved 14 Aug 2026 | Source-repository analysis `[SECONDARY: derived index]` | https://deepwiki.com/nextcloud/desktop/4.1-macos-integration |
| iCloud pinning uses `com.apple.fileprovider.pinned` xattr; 10-item Finder cap; no pinned-space accounting | Howard Oakley, Eclectic Light Co. | 30 Sep 2024 | Independent technical analysis (log-traced) | https://eclecticlight.co/2024/09/30/how-icloud-has-changed-in-sequoia-pinning-and-more/ |
| Drive quotas: 1M/min/project, 325k/min/user, method unit costs, 750 GB/day, 5 TB max file, backoff formula | Google Workspace Drive API docs | Retrieved 14 Aug 2026 | Official API documentation | https://developers.google.com/workspace/drive/api/guides/limits |
| `changes.list` chronological; `nextPageToken`/`newStartPageToken` semantics; notifications carry no detail | Google Workspace Drive API docs | Retrieved 14 Aug 2026 | Official API documentation | https://developers.google.com/workspace/drive/api/guides/manage-changes |
| Push requires HTTPS + valid CA cert; changes channel max 604800s; no auto-renew; empty bodies | Google Workspace Drive API docs | Retrieved 14 Aug 2026 | Official API documentation | https://developers.google.com/workspace/drive/api/guides/push |
| Resumable: 5 MB threshold, 256 KB chunk multiples, 1-week session URI, 308 + `Range` semantics, 4xx = restart | Google Workspace Drive API docs | Retrieved 14 Aug 2026 | Official API documentation | https://developers.google.com/workspace/drive/api/guides/manage-uploads |
| `files.export` "limited to 10 MB" | Google Workspace Drive API reference | Retrieved 14 Aug 2026 | Official API reference | https://developers.google.com/workspace/drive/api/reference/rest/v3/files/export |
| `md5Checksum`/`sha256Checksum`/`headRevisionId` absent for Docs Editors; `version` monotonic; `shortcutDetails` create-only | Google Workspace Drive API reference | Retrieved 14 Aug 2026 | Official API reference | https://developers.google.com/workspace/drive/api/reference/rest/v3/files |
| Export format matrix incl. Docs→Markdown, Sheets CSV first-sheet-only | Google Workspace Drive API docs | Retrieved 14 Aug 2026 | Official API documentation | https://developers.google.com/workspace/drive/api/guides/ref-export-formats |
| PKCE "Recommended" not required; S256 vs `plain` default; loopback redirect; custom schemes unsupported; OOB removed | Google Identity docs | Retrieved 14 Aug 2026 | Official protocol documentation | https://developers.google.com/identity/protocols/oauth2/native-app |
| `fileproviderd` observed reverting shell fs operations under Desktop/Documents sync | anthropics/claude-code issue #47241 | 2026 | Public issue report `[SECONDARY: single-reporter]` | https://github.com/anthropics/claude-code/issues/47241 |

**Sources discarded under source discipline:** SEO aggregator and content-farm results returned by search (generic "top cloud sync tools" pages, Wikipedia entries for *Memory footprint* and *macOS Monterey*, jailbreak-oriented memory-limit wikis, and unrelated Esri/PojavLauncher jetsam pages) were dropped rather than cited with a caveat — none is authoritative on FileProvider or Drive API behaviour. The Apriorit and Claudio Cambra posts were retained only for the single narrow technical points they assert about API ergonomics (completion-handler-based API requiring `Task` bridging), which are independently verifiable against the Apple reference.

---

## Knowledge Gaps

**Absent from any documentation (Apple publishes nothing):**
- Spotlight indexing semantics for File Provider domains — whether dataless items are indexed from enumerated metadata, and what the extension must do.
- QuickLook behaviour on dataless items — whether preview forces materialization.
- Any documented macOS memory limit for File Provider extension processes. The 20 MB figure is iOS-scoped and unconfirmed by Apple [developer.apple.com](https://developer.apple.com/forums/thread/804378).
- Whether SQLite/GRDB in WAL mode across an App Group container is a supported pattern between a File Provider extension and its host app on macOS.

**Absent because nobody benchmarks it publicly:**
- Enumeration throughput (items/sec), `fileproviderd` overhead at 100k+ item domains, and sustained `fetchContents` throughput. No vendor publishes these; Apple provides none.
- `MenuBarExtra` vs `NSStatusItem` idle cost on macOS 14–26.

**Contested:**
- Whether macOS exposes non-replicated mode at all. Public API says no; Oakley's log analysis says iCloud Drive uses both, likely via private API [eclecticlight.co](https://eclecticlight.co/2024/09/30/how-icloud-has-changed-in-sequoia-pinning-and-more/). Practical resolution: third parties have one mode.

**Not documented by Google:**
- `changes.list` history retention and whether a stored `startPageToken` ever expires. The *Manage changes* guide "says nothing about how long change history is retained, page token expiry, quota, or rate limits" [developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-changes). You must handle token rejection and map it to `NSFileProviderError.syncAnchorExpired` regardless.
- Whether `files.export` returns a distinguishable error at the 10 MB boundary [developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/export).

---

## Recommended Next Steps

1. **Build a 48-hour spike proving the four core flows against a real Drive account, then measure.** Domain add → enumerate → `fetchContents` → `enumerateChanges` from a `startPageToken`, using the FruitBasket sample as the skeleton. *Rationale:* this exercises every unresolved integration risk at once (persistent-identifier mapping, same-volume temp URLs, sync-anchor serialisation) and produces the throughput numbers no public source provides. It also settles the SQLite-across-App-Group question empirically rather than by argument.

2. **Decide the push-notification architecture before any other scoping.** `changes.watch` demands a publicly-reachable HTTPS endpoint with a CA-issued certificate [developers.google.com](https://developers.google.com/workspace/drive/api/guides/push), which a desktop-only product cannot provide. *Rationale:* this is the only finding here that changes the product's cost structure — polling keeps you client-only with 15–60s latency; a relay buys near-instant sync and adds servers, per-user channel renewal (max 7 days, no auto-renew) and ongoing ops. It is a scope-and-cost call, not a technical one, and everything downstream depends on it.

3. **Prototype recursive pinning both ways on a ≥10,000-item, ≥8-deep hierarchy and compare.** Declarative (`.downloadEagerlyAndKeepDownloaded` + `.inherited`) versus a manual bounded queue. *Rationale:* the declarative route is strongly indicated by the API shape but no source documents how aggressively the system materializes an inherited subtree, or how it interacts with Drive's 325,000 units/min/user ceiling. Measure both wall-clock time and 403/429 rate.

4. **Empirically resolve the Spotlight and QuickLook gaps.** Populate a domain with dataless items, then `mdfind` against the domain path and Space-bar-preview a dataless file while watching `fetchContents`. *Rationale:* if QuickLook forces materialization, column-view browsing silently downloads whole folders — a bandwidth and quota problem that would be discovered by users rather than by you.

5. **Audit the Google Workspace file path against real user corpora before committing to shortcuts-vs-export.** Sample `files.list` for `application/vnd.google-apps.*` share of item count, and measure what fraction of Docs exceed the 10 MB export ceiling [developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/export). *Rationale:* if Workspace-native files dominate a typical Drive, "offline access" is largely unachievable in the terms users expect, and that should shape the product promise rather than be discovered post-launch.
