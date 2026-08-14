---
title: "Architecture for a macOS Google Drive client using Replicated File Provider"
run_id: dr_58dc6363725f83a6
question: "Comprehensive Technical Architecture & Implementation Guide for building a native macOS Tahoe / Sonoma (macOS 15/16) Google Drive Client using Apple FileProvider Framework (NSFileProviderReplicatedExtension):\n\n1. macOS FileProvider Architecture & Modern Extension Lifecycle:\n   - NSFileProviderReplicatedExtension vs legacy FileProvider / FUSE / FinderSync in macOS 14/15/16 Tahoe.\n   - Domain lifecycle (NSFileProviderDomain, NSFileProviderManager, addDomain, removeDomain, signalEnumerator).\n   - Multi-process architecture: Host App (SwiftUI MenuBarExtra/Settings) vs Extension process vs XPC Services vs Shared App Group / Shared SQLite (GRDB) storage.\n   - Working set management, root container hierarchy, and delta enumeration (NSFileProviderChangeObserver).\n\n2. On-Demand Materialization, Eviction & Recursive Directory Downloading:\n   - Handling dataless/placeholder files vs fully materialized files (fetchContentsForItemWithIdentifier, createItemBasedOnTemplate, modifyItem).\n   - How to implement recursive folder download / \"Pin for Offline\" / \"Make Available Offline\" across deep hierarchies without blowing memory or hitting thread pool starvation.\n   - Eviction mechanics (NSFileProviderManager.evictItem(identifier:), handling purgeable space, cache policies).\n   - Handling Google Workspace proprietary files (Google Docs, Sheets, Slides with mime type application/vnd.google-apps.* - web URL shortcuts vs export formats).\n\n3. Finder Native UI Integration, Badges, Progress & Status:\n   - Native Finder progress reporting (NSProgress publishing, byte counting, pie-chart progress in Finder columns/list view, Finder status bar).\n   - Item decorations and badges (NSFileProviderItemDecorating, decoration identifiers, custom badge icons for syncing, synced, cloud-only, error).\n   - Finder Context Menu actions (NSFileProviderCustomAction, \"Keep Downloaded\", \"Evict / Free Up Space\", \"Copy Google Drive Link\", \"Share\").\n   - QuickLook, thumbnail generation (fetchThumbnailsForItemIdentifiers), and Spotlight metadata indexing.\n\n4. Menu Bar Companion App & Sync Status Monitoring:\n   - Architecture for a lightweight, high-performance macOS Menu Bar app (SwiftUI MenuBarExtra / NSStatusItem).\n   - Real-time communication between the FileProvider Extension and the Menu Bar app (XPC, Darwin Notifications, Shared Memory/File, or App Group Database observation).\n   - Presenting live sync queues, upload/download throughput, progress bars, pause/resume sync, storage quota visualization, error/conflict resolution UI, and multi-account switching.\n\n5. Google Drive API v3 Integration & Sync Engine:\n   - OAuth 2.0 with PKCE and secure token storage in macOS Keychain (Shared Keychain Access Group).\n   - Delta sync & change tracking: changes.list with startPageToken, push notifications (webhooks/Cloud PubSub vs polling fallback), rate-limit handling (429 exponential backoff, userRateLimitExceeded).\n   - Upload & download mechanics: Resumable chunked uploads, multipart uploads, md5Checksum verification, ETag/version matching.\n   - Conflict resolution strategies (local vs remote collisions, simultaneous edits, revision tracking).\n\n6. macOS Tahoe / Modern macOS Edge Cases, Performance & Security:\n   - Sandboxing requirements, Entitlements (com.apple.developer.fileprovider.testing-mode, App Groups, Keychain, Network Client).\n   - File system events, xattr (extended attributes) management, handling atomic file saves by apps (e.g. TextEdit, Xcode, Office).\n   - Performance benchmarks, memory constraints on extension processes (macOS memory limits for FileProvider extensions), disk I/O optimization."
provider: openai
model: gpt-5.6-terra
tier: fast
archetype: technical
sources: 96
tools: [google_search, url_context, code_execution]
estimated_cost_usd: 3.50
completed: 2026-08-14T10:31:40.751Z
---
## Executive Summary

- **(High Confidence)** Build this as a **replicated File Provider**, not FUSE, Finder Sync, or the legacy `NSFileProviderExtension`: on macOS, Apple explicitly directs developers to implement an `NSObject` conforming to `NSFileProviderReplicatedExtension` and `NSFileProviderEnumerating`; the system, not the provider, owns local replication, dataless placeholders, materialization, and cache eviction. [Apple Developer Documentation, “NSFileProviderExtension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderextension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderextension?changes=_10_5&utm_source=openai))

- **(High Confidence)** The correct production topology is: **menu-bar host app + File Provider extension + shared app-group operational store + Keychain-shared credentials**. Treat the extension as the authoritative sync executor for File Provider callbacks; treat the menu-bar app as a control plane and observer, not as the sole sync daemon. <INFERENCE from="[Apple File Provider replicated-extension lifecycle; Apple App Groups IPC documentation]">This preserves correctness when the host UI is not running and avoids coupling Finder operations to a UI process.</INFERENCE> [Apple Developer Documentation, “Replicated File Provider extension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension?utm_source=openai)) [Apple Developer Documentation, “App Groups Entitlement,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.application-groups) ([developer.apple.com](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.application-groups?utm_source=openai))

- **(High Confidence)** Model each Google account as an independent `NSFileProviderDomain`. Adding a domain causes the system to instantiate a provider for that domain; removing a macOS domain can retain downloaded or unsynced local data through the applicable removal mode. [Apple Developer Documentation, “NSFileProviderDomain,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain?changes=_4&utm_source=openai)) [Apple Developer Documentation, “Synchronizing files using file provider extensions,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions) ([developer.apple.com](https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions?changes=lat_3_5&utm_source=openai))

- **(High Confidence)** Implement “Pin for Offline” as a durable **offline-root policy plus bounded recursive work queue**, not as one giant recursive task or a synchronous traversal in a File Provider callback. Use `NSFileProviderContentPolicy.downloadEagerlyAndKeepDownloaded` for pinned leaf items, enumerate folders in pages, enqueue children persistently, and issue bounded `requestDownloadForItem` work. [Apple Developer Documentation, “NSFileProviderContentPolicy,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidercontentpolicy) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidercontentpolicy?changes=_2___8_8&utm_source=openai)) [Apple Developer Documentation, “NSFileProviderManager,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager?changes=_2_8_1&utm_source=openai))

- **(High Confidence)** Do not promise a guaranteed Finder “pie chart,” Finder status-bar message, or arbitrary custom transfer UI. The documented contract is to return `Progress` from File Provider operations, expose `isDownloading` / `isUploading` / error properties on items, and observe `globalProgress(for:)` for aggregate upload/download state. Finder controls the exact rendering. [Apple Developer Documentation, “globalProgress(for:),” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress(for:)) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress%28for%3A%29?language=objc&utm_source=openai)) [Apple Developer Documentation, “NSFileProviderItemProtocol,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol?changes=__6&utm_source=openai))

- **(High Confidence)** Google Workspace-native documents must not be represented as normal editable blob files. Google documents, Sheets, and Slides cannot be downloaded as binary media; they must be opened as web links or exported to a chosen format. The recommended Finder representation is a read-only `.webloc`-style item opening `webViewLink`, with separate explicit “Export Copy” actions. [Google for Developers, “Files and folders overview,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/about-files) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/about-files?utm_source=openai)) [Google for Developers, “Export MIME types for Google Workspace documents,” last updated 2026-04-20.](https://developers.google.com/workspace/drive/api/guides/ref-export-formats) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/ref-export-formats?authuser=2&utm_source=openai))

- **(High Confidence)** Google Drive delta synchronization should use `changes.getStartPageToken` followed by paginated `changes.list`; consume `nextPageToken` until exhausted, then atomically persist `newStartPageToken`. Google’s current documented `changes.list` maximum page size is **1,000**, and the documented quota is **1,000,000 quota units per minute per project**, **325,000 per minute per user per project**, and **1 TB daily egress per project**. [Google for Developers, “Method: changes.list,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/reference/rest/v3/changes/list) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/changes/list?utm_source=openai)) [Google for Developers, “Usage limits,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/limits) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits?utm_source=openai))

- **(High Confidence)** Correct the platform naming in the project plan: **macOS Sonoma is macOS 14, Sequoia is macOS 15, and Tahoe is macOS 26—not macOS 16**. Apple released macOS Tahoe / macOS 26 on September 15, 2025. [Apple, “New versions of Apple’s software platforms are available today,” September 15, 2025.](https://www.apple.com/newsroom/2025/09/new-versions-of-apples-software-platforms-are-available-today/) ([apple.com](https://www.apple.com/newsroom/2025/09/new-versions-of-apples-software-platforms-are-available-today/?utm_source=openai))

---

## Detailed Findings

### 1. Comprehensive Technical Architecture & Implementation Guide for a native macOS Tahoe / Sonoma Google Drive client using Apple FileProvider

### 1.1 Platform decision: replicated File Provider versus legacy alternatives

**(High Confidence)** Use `NSFileProviderReplicatedExtension` on macOS 14/15/26. A replicated extension makes the operating system responsible for storing local copies, placeholder lifecycle, materialization, and cache management; the provider synchronizes metadata and bytes with the remote service. Apple’s macOS guidance specifically says not to use the old `NSFileProviderExtension` class on macOS. [Apple Developer Documentation, “Replicated File Provider extension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension?utm_source=openai)) [Apple Developer Documentation, “NSFileProviderExtension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderextension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderextension?changes=_10_5&utm_source=openai))

| Architecture option | Native Finder namespace | System-managed dataless files | Native materialization / eviction | Finder decorations and File Provider actions | Recommended for this product | Parameter Count | Context Window | Latency | Cost | License |
|---|---:|---:|---:|---:|---:|---|---|---|---|---|
| `NSFileProviderReplicatedExtension` | Yes | Yes | Yes | Yes | **Yes** | N/A | N/A | System- and network-dependent; Apple publishes no SLA | Apple platform API; no separate framework fee | Apple SDK terms |
| Legacy `NSFileProviderExtension` | No for macOS implementation path | Not applicable | Provider-managed | Not the modern macOS path | No | N/A | N/A | N/A | N/A | Apple SDK terms |
| FUSE / macFUSE mount | Finder-visible volume only | No File Provider semantics | Provider-owned | No File Provider decoration/action contract | No | N/A | N/A | Provider-dependent | Operational/support cost | Varies |
| Finder Sync extension alone | Finder integration only | No | No | Finder Sync menu/badge scope only | No | N/A | N/A | N/A | N/A | Apple SDK terms |

**(High Confidence)** FUSE is not inherently technically impossible, but it is the wrong architecture for the requested product because it cannot obtain the system-managed replicated File Provider lifecycle: dataless items, File Provider eviction, File Provider item states, working-set tracking, File Provider custom actions, and File Provider-provided Finder integration. <INFERENCE from="[Apple’s replicated File Provider contract; Apple’s macOS direction away from NSFileProviderExtension]">A FUSE implementation would re-create a less integrated cache and synchronization system while still failing to match the requested Finder-native behavior.</INFERENCE> [Apple Developer Documentation, “File Provider,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/FileProvider) ([developer.apple.com](https://developer.apple.com/documentation/FileProvider?utm_source=openai))

---

### 1.2 Recommended target and process architecture

**(High Confidence)** Ship these targets:

```text
GoogleDriveFinder.app
├── Host App target
│   ├── SwiftUI Settings scene
│   ├── MenuBarExtra status UI
│   ├── OAuth coordinator
│   ├── Account/domain manager
│   └── Read model / control-plane commands
│
├── File Provider Extension target
│   ├── NSFileProviderReplicatedExtension
│   ├── NSFileProviderEnumerating
│   ├── NSFileProviderCustomAction
│   ├── NSFileProviderThumbnailing
│   ├── Optional NSFileProviderPartialContentFetching
│   └── Sync engine adapters
│
├── SharedCore framework/package
│   ├── Drive API client
│   ├── SQLite schema and migrations
│   ├── Item/version mapping
│   ├── Transfer scheduler
│   ├── Conflict policy
│   └── Codable/XPC command contracts
│
└── Optional File Provider UI extension
    └── Authentication repair, conflict-resolution UI, rich contextual UI
```

**(High Confidence)** The host app and File Provider extension must be considered independent processes with independent lifetimes. A File Provider extension instance is created per domain; do not hold essential state only in memory, and do not assume the host app is running when Finder invokes the extension. [Apple Developer Documentation, “NSFileProviderDomain,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain?changes=_4&utm_source=openai))

**(High Confidence)** Use a shared App Group container for operational state, and a shared Keychain access group for refresh tokens. App Groups support shared containers and multiple IPC mechanisms—including XPC, Mach IPC, shared memory, POSIX semaphores, and Unix domain sockets—and registered App Groups also act as Keychain access groups. [Apple Developer Documentation, “App Groups Entitlement,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.application-groups) ([developer.apple.com](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.application-groups?utm_source=openai)) [Apple Developer Documentation, “Keychain Access Groups Entitlement,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/BundleResources/Entitlements/keychain-access-groups) ([developer.apple.com](https://developer.apple.com/documentation/BundleResources/Entitlements/keychain-access-groups?changes=_3_3&utm_source=openai))

**Recommended ownership model**

| Component | Owns | Must not own exclusively | Failure behavior |
|---|---|---|---|
| File Provider extension | File Provider callbacks; Drive transfer execution; remote-change ingestion; item version mapping; pending local upload processing | UI-only state; credentials in plaintext; transient recursive-download state | Resumes from persistent DB work queues and Drive page tokens |
| Host menu-bar app | Account login; domain add/remove; status rendering; durable user commands; settings; conflict UI | Finder sync correctness; materialization correctness | Shows stale-but-labeled-last-updated state, rehydrates on next DB notification |
| Shared SQLite state | Item metadata cache; page tokens; transfer rows; pin roots; command queue; error rows; conflict records | OAuth secrets | Transactional restart recovery |
| Keychain | Refresh tokens; account identity bindings; optional database key material | Queue state, file metadata | Requires re-authentication on access failure |

**(Medium Confidence)** Use a “single logical writer” discipline for the shared database: the File Provider extension writes sync state and the host app writes only durable user-intent commands such as `pauseDomain`, `pinRoot`, `unpinRoot`, and `retryTransfer`; all state transitions are made by one transaction coordinator in shared code. <INFERENCE from="[separate host/extension processes; GRDB’s multi-process database-sharing guidance; SQLite permits only one writer at a time]">This eliminates races where the menu app and extension overwrite transfer states independently.</INFERENCE> [GRDB.swift repository, “Sharing a Database” and concurrency documentation, accessed 2026-08-14.](https://github.com/groue/GRDB.swift) ([github.com](https://github.com/groue/GRDB.swift?utm_source=openai))

**(Medium Confidence)** GRDB `DatabasePool` is appropriate for high-frequency read status views because it uses WAL mode and supports concurrent reads, but it does not solve application-level write-conflict policy; SQLite still serializes writers. [GRDB.swift repository, accessed 2026-08-14.](https://github.com/groue/GRDB.swift) ([github.com](https://github.com/groue/GRDB.swift?utm_source=openai)) [GRDB.swift, “Why Adopt GRDB?,” accessed 2026-08-14.](https://github.com/groue/GRDB.swift/blob/master/Documentation/WhyAdoptGRDB.md) ([github.com](https://github.com/groue/GRDB.swift/blob/master/Documentation/WhyAdoptGRDB.md?utm_source=openai))

**Implementation rule:** use database observation and a coalesced app-group notification for UI refresh; use XPC for request/response commands that need an immediate reply; do not use Darwin notifications as the source of truth.

| IPC mechanism | Use | Do not use | Decision |
|---|---|---|---|
| Shared App Group SQLite + coalesced notification | Durable queue, status snapshots, restart recovery | Sensitive tokens, synchronous RPC | **Primary state channel** |
| `NSXPCConnection` | Immediate host-to-helper commands; structured request/reply | Long-lived sync truth | **Optional control channel** |
| `NSFileProviderService` | Item-scoped custom service operations | General global sync-status bus | **Use only for item-associated service features** |
| Shared memory / Unix socket | Specialized high-rate telemetry only | Core correctness or persistence | Usually unnecessary |
| Polling database observation | UI consistency fallback | File Provider signaling | Required fallback |

Apple documents `NSXPCConnection` as a bidirectional communication channel between processes. [Apple Developer Documentation, “XPC,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/foundation/xpc) ([developer.apple.com](https://developer.apple.com/documentation/foundation/xpc?changes=_8%2C_8&utm_source=openai)) Apple documents `NSFileProviderService` as an XPC-backed custom channel that performs actions only on items managed by the File Provider extension. [Apple Developer Documentation, “NSFileProviderService,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/foundation/nsfileproviderservice) ([developer.apple.com](https://developer.apple.com/documentation/foundation/nsfileproviderservice?changes=_5&utm_source=openai))

---

### 1.3 Domain lifecycle and account lifecycle

**(High Confidence)** Create one `NSFileProviderDomain` per Drive account or per account-plus-root configuration. Domains are Finder sidebar locations and can partition independent item sets; Apple’s sample uses a unique account identifier as the domain identifier. [Apple Developer Documentation, “Synchronizing files using file provider extensions,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions) ([developer.apple.com](https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions?changes=lat_3_5&utm_source=openai))

```swift
let domain = NSFileProviderDomain(
    identifier: NSFileProviderDomainIdentifier(rawValue: accountUUID.uuidString),
    displayName: account.displayName
)

try await NSFileProviderManager.add(domain)
```

**(High Confidence)** `addDomain` is asynchronous and results in a new extension instance for the domain. On first registration, the system immediately asks for enumerators. [Apple Developer Documentation, “addDomain,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/2890934-adddomain) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/2890934-adddomain?changes=lat_3_1_4_6_1_1&language=objc&utm_source=openai)) [Apple Developer Documentation, “Synchronizing files using file provider extensions,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions) ([developer.apple.com](https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions?changes=lat_3_5&utm_source=openai))

**Recommended lifecycle**

1. Host app completes OAuth and writes account metadata plus a Keychain token reference.
2. Host app creates the File Provider domain.
3. Extension initializes per-domain dependencies from the App Group.
4. Root enumeration returns `rootContainer`, top-level Drive roots, optional Shared Drives, and the required working-set enumerator.
5. Extension obtains or validates a Drive `startPageToken`.
6. Sync engine fetches initial metadata in bounded pages.
7. Extension updates local DB and calls `signalEnumerator(for:)` only for affected containers and the working set.
8. Host app reads aggregate status and exposes controls.
9. Account removal pauses transfer scheduling, marks the domain as disconnecting, clears auth, then removes the domain with an explicit preservation policy.

**(High Confidence)** When remote content changes, call `signalEnumerator(for:)` for the changed parent/container; if the working set is affected, signal the working set too. Apple states that the system tracks a folder only while it has an active enumerator, but always tracks the working set. [Apple Developer Documentation, “Tracking Your File Provider’s Changes,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/tracking-your-file-provider-s-changes) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/tracking-your-file-provider-s-changes?utm_source=openai))

---

### 1.4 Root hierarchy, working set, and delta enumeration

**(High Confidence)** Implement at least these container identifiers:

| File Provider container | Drive mapping | Enumeration behavior |
|---|---|---|
| `.rootContainer` | Synthetic account root | Return “My Drive,” Shared Drives, Shared with me / shortcuts policy, and optionally Trash |
| Drive folder ID | `files.list` query by parent or cached child table | Page children; return metadata placeholders |
| `.workingSet` | Materialized items + favorites + recents + pinned roots + items with pending local changes | Must support changes enumeration |
| `.trashContainer` | Google Drive trash | Optional, but recommended for coherent Finder semantics |

**(High Confidence)** A dataless folder means the system knows the folder exists but has not enumerated its children; a materialized folder has had its contents enumerated. A dataless document has metadata but not bytes; a materialized document has bytes. [Apple Developer Documentation, “Synchronizing the File Provider Extension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension?utm_source=openai))

**(High Confidence)** The working set must contain all materialized items when using a replicated File Provider unless the provider otherwise includes all remote items. Apple states this explicitly because remote updates must reach local materialized copies. [Apple Developer Documentation, “Synchronizing the File Provider Extension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension?utm_source=openai))

**Recommended working-set table**

```sql
CREATE TABLE working_set_membership (
  domain_id TEXT NOT NULL,
  item_id TEXT NOT NULL,
  reason TEXT NOT NULL, -- materialized, pinned, favorite, recent, pending_upload, conflict
  updated_at REAL NOT NULL,
  PRIMARY KEY (domain_id, item_id, reason)
);
```

**(High Confidence)** Implement `materializedItemsDidChange` and enumerate `NSFileProviderManager.enumeratorForMaterializedItems()` from its saved sync anchor. Add newly materialized items to the working set and remove entries that become dataless unless another membership reason remains. [Apple Developer Documentation, “Synchronizing the File Provider Extension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension?utm_source=openai))

**(High Confidence)** The working-set enumerator must implement `enumerateChanges(for:from:)`; if its sync anchor has been aged out, report `NSFileProviderError.Code.syncAnchorExpired` so the system re-enumerates. [Apple Developer Documentation, “Synchronizing files using file provider extensions,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions) ([developer.apple.com](https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions?changes=lat_3_5&utm_source=openai))

---

### 1.5 Item identity, Drive metadata mapping, and versions

**(High Confidence)** Use opaque File Provider identifiers derived from stable Drive file IDs; do not use filenames or paths as identifiers.

```text
File Provider item identifier:
gdrive:<domainUUID>:<driveId-or-myDrive>:<googleFileId>
```

**(High Confidence)** A File Provider item requires a persistent item identifier, filename, and parent item identifier. Its version object has separate content and metadata components, allowing metadata updates without forcing byte transfer. [Apple Developer Documentation, “NSFileProviderItemProtocol,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol?changes=__6&utm_source=openai)) [Apple Developer Documentation, “NSFileProviderItemVersion,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemversion) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemversion?utm_source=openai))

**Recommended version mapping**

| File Provider version component | Drive source | Rationale |
|---|---|---|
| `contentVersion` | `fileId + version + md5Checksum` for binary blobs; `fileId + version + export-format-policy` for Workspace docs | Drive’s `version` is monotonically increasing for server-side changes; MD5 applies only to binary content |
| `metadataVersion` | `fileId + version + name + parents + trashed + permissions/capabilities subset` | Captures rename, move, permission, and metadata updates |
| `versionIdentifier` | SHA-256 of the serialized File Provider version payload | Fits File Provider’s opaque version model |

Google’s Drive v3 `version` is an output-only monotonic file version that reflects every server-side change; `md5Checksum` applies only to binary Drive content. [Google for Developers, “REST Resource: files,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/reference/rest/v3/files) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files?hl=en&utm_source=openai))

**(High Confidence)** Do not claim Drive’s `md5Checksum` protects Workspace document exports: Google documents it only for binary content, not Docs Editors files or shortcuts. [Google for Developers, “REST Resource: files,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/reference/rest/v3/files) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files?authuser=4&utm_source=openai))

---

### 1.6 On-demand materialization and local edits

**(High Confidence)** Implement all required replicated-extension lifecycle operations:

```swift
final class DriveProvider: NSObject,
    NSFileProviderReplicatedExtension,
    NSFileProviderCustomAction,
    NSFileProviderThumbnailing,
    NSFileProviderPartialContentFetching {

    func item(for identifier: NSFileProviderItemIdentifier,
              request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress

    func fetchContents(for identifier: NSFileProviderItemIdentifier,
                       version: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress

    func createItem(basedOn template: NSFileProviderItem,
                    fields: NSFileProviderItemFields,
                    contents: URL?,
                    options: NSFileProviderCreateItemOptions,
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (
                        NSFileProviderItem?,
                        NSFileProviderItemFields,
                        Bool,
                        Error?
                    ) -> Void) -> Progress

    func modifyItem(_ item: NSFileProviderItem,
                    baseVersion: NSFileProviderItemVersion,
                    changedFields: NSFileProviderItemFields,
                    contents: URL?,
                    options: NSFileProviderModifyItemOptions,
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (
                        NSFileProviderItem?,
                        NSFileProviderItemFields,
                        Bool,
                        Error?
                    ) -> Void) -> Progress

    func deleteItem(identifier: NSFileProviderItemIdentifier,
                    baseVersion: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions,
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress
}
```

These methods are required by `NSFileProviderReplicatedExtension`. [Apple Developer Documentation, “NSFileProviderReplicatedExtension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension?changes=_8_6&utm_source=openai))

**(High Confidence)** `fetchContents(for:)` should stream a Drive blob into a temporary staging file, verify final byte count and checksum where Drive provides one, then complete with the staging URL and refreshed `NSFileProviderItem`. Do not load whole files into `Data`. <INFERENCE from="[File Provider returns a URL for fetched content; Google Drive supports binary checksums and resumable transfers]">A file-backed transfer path avoids extension-memory amplification for multi-gigabyte blobs.</INFERENCE> [Apple Developer Documentation, “NSFileProviderReplicatedExtension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension?changes=_8_6&utm_source=openai)) [Google for Developers, “REST Resource: files,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/reference/rest/v3/files) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files?authuser=4&utm_source=openai))

**(High Confidence)** Map Finder-originated local creates, edits, renames, moves, xattr changes, and deletes through `createItem`, `modifyItem`, and `deleteItem`; do not attempt to detect edits by watching the File Provider root with your own FSEvents-based shadow sync loop. File Provider is the authoritative local-change delivery mechanism. <INFERENCE from="[replicated extension required create/modify/delete callbacks; system owns local replica]">Adding an independent file watcher would create duplicate and potentially contradictory change detection.</INFERENCE> [Apple Developer Documentation, “NSFileProviderReplicatedExtension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension?changes=_8_6&utm_source=openai))

**(High Confidence)** Preserve File Provider-managed extended attributes only when they are in the `changedFields` set and policy permits them. Apple exposes `extendedAttributes`, `tagData`, `fileSystemFlags`, and `typeAndCreator` as File Provider metadata fields. [Apple Developer Documentation, “NSFileProviderItemProtocol,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol?changes=__6&utm_source=openai))

**(Medium Confidence)** For atomic-save behavior from TextEdit, Xcode, Microsoft Office, and similar software, design for create–replace–delete sequences rather than assuming an in-place `modifyItem` write. Persist a short-lived “replacement correlation” record keyed by parent, normalized filename, base version, and operation time; reconcile it after the File Provider callbacks settle. <INFERENCE from="[macOS applications may perform atomic replacement; File Provider reports distinct create/modify/delete operations]">This reduces false duplicate creation and accidental remote deletion during atomic saves.</INFERENCE> [Apple Developer Documentation, “Files and directories,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/technologyoverviews/files-and-directories) ([developer.apple.com](https://developer.apple.com/documentation/technologyoverviews/files-and-directories?utm_source=openai))

---

### 1.7 Recursive “Pin for Offline” and “Free Up Space”

**(High Confidence)** The File Provider manager exposes `requestDownloadForItem`, but the public API does not document a recursive “download this folder tree” primitive. Therefore, recursive offline support must be an application-level durable scheduler. [Apple Developer Documentation, “requestDownloadForItemWithIdentifier,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/requestdownloadforitemwithidentifier:requestedrange:completionhandler:) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/requestdownloadforitemwithidentifier%3Arequestedrange%3Acompletionhandler%3A?language=objc&utm_source=openai))

**Recommended algorithm**

```text
Custom Action: Make Available Offline(folderID)
    1. In one SQLite transaction:
       - create or update offline_root(folderID, state = discovering)
       - enqueue discover-folder(folderID)
       - mark root namespace/content policy as pinned
    2. Return promptly from Finder action after durable acceptance.
    3. Worker processes queue:
       a. enumerate one folder page at a time
       b. persist children and continuation token
       c. enqueue child folders for discovery
       d. enqueue blobs for materialization
       e. skip Workspace-native docs or enqueue shortcut metadata only
    4. Bounded download workers call requestDownloadForItem.
    5. Persist per-item state and retry schedule.
    6. Complete root only when all descendant jobs are terminal.
```

**(High Confidence)** Use `NSFileProviderContentPolicy.downloadEagerlyAndKeepDownloaded` for pinned file items, `downloadLazily` for ordinary cloud-only content, and `downloadLazilyAndEvictOnRemoteUpdate` only for content where replacing local bytes after a remote change is acceptable. [Apple Developer Documentation, “NSFileProviderContentPolicy,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidercontentpolicy) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidercontentpolicy?changes=_2___8_8&utm_source=openai))

**(Medium Confidence)** Keep recursive discovery and materialization separate: discover folder metadata with a small bounded queue; materialize blob contents through a second bounded queue; prevent a single deep tree from monopolizing all executor threads. <INFERENCE from="[File Provider folder enumeration is metadata-driven; materialization is a separate operation; extension processes have no public memory/SLA guarantees]">Separating queues prevents slow content transfers from starving hierarchy traversal or Finder-demanded materializations.</INFERENCE> [Apple Developer Documentation, “Synchronizing the File Provider Extension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension?utm_source=openai))

**Recommended initial scheduler limits — configuration defaults, not empirical claims**

| Work class | Recommended initial cap | Why |
|---|---:|---|
| Folder enumeration | 2 concurrent operations per domain | Preserves responsiveness and avoids metadata burst amplification |
| Blob downloads | 2–4 concurrent operations per domain | Avoids disk/network saturation while keeping progress visible |
| Resumable uploads | 1–2 concurrent operations per domain | Limits conflict surface and quota pressure |
| Thumbnail fetches | 2 concurrent operations, low priority | Prevents visual browsing from competing with user-opened files |
| Per-domain queued records loaded into memory | 100–500 records at once | Ensures deep trees remain disk-backed rather than memory-backed |

<CONFIDENCE:LOW>[The exact concurrency defaults above are engineering starting points, not Apple- or Google-published performance targets; validate them with fault-injection and large-tree benchmarks.]</CONFIDENCE:LOW>

**(High Confidence)** Evict through `NSFileProviderManager.evictItem(identifier:)`, never by deleting files from the File Provider storage path. An eviction can fail with `nonEvictable`, `nonEvictableChildren`, or `unsyncedEdits`; the system also avoids converting materialized items to dataless state if they have pending unsynchronized changes. [Apple Developer Documentation, “NSFileProviderManager,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager?changes=_2_8_1&utm_source=openai)) [Apple Developer Documentation, “NSFileProviderError,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidererror) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidererror?changes=_2_8_1&utm_source=openai)) [Apple Developer Documentation, “Synchronizing the File Provider Extension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension?utm_source=openai))

**Eviction policy**

| User action | Persistent policy update | File Provider action | Expected result |
|---|---|---|---|
| Make Available Offline | Add offline root; set eager/keep policy | Enumerate and request downloads | Descendants remain materialized absent unsynced/error conditions |
| Free Up Space | Remove offline-root membership | `evictItem` for eligible leaves, bottom-up | Converts local copies to dataless where possible |
| Keep Downloaded | Set leaf or root pin policy | Request download if needed | Prevent automatic eviction for pinned policy |
| Remote content update on cloud-only file | Maintain lazy/evict-on-update policy | Signal changed parent and working set | Existing cached version may become dataless or refresh as policy requires |

**(Medium Confidence)** `NSFileProviderNamespacePolicy.materializeEagerly` appears to provide a future native folder-level eager-materialization policy, including prevention of eviction under low disk pressure, but Apple currently labels this API **Beta**. Do not make the production offline feature depend solely on it until it is final and validated on released macOS 26 builds. [Apple Developer Documentation, “NSFileProviderNamespacePolicy,” Beta documentation, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidernamespacepolicy) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidernamespacepolicy?changes=_1&utm_source=openai))

---

### 1.8 Google Workspace-native document handling

**(High Confidence)** Treat these as separate content classes:

| Drive object | Finder representation | Read/write policy | Offline policy |
|---|---|---|---|
| Binary blob, e.g. PDF/JPEG/ZIP | Normal file | Full File Provider create/modify/fetch | Supported |
| Folder | Folder | Metadata and hierarchy | Enumerate; recursive pin applies |
| Google Doc / Sheet / Slide | `.webloc`-like read-only link or a dedicated URL shortcut item | Open browser/editor; do not expose as editable blob | Pin stores link metadata, not document bytes |
| Explicit export copy | `.docx`, `.xlsx`, `.pptx`, PDF, etc. | Separate user-created/exported file | Supported as an independent blob |
| Drive shortcut | Alias/shortcut-like metadata item | Follow target policy | Target-dependent |

Google documents that folders, Google Workspace documents, Drive shortcuts, and third-party shortcuts cannot be uploaded or downloaded as ordinary file content; Workspace documents can be exported in compatible formats. [Google for Developers, “Files and folders overview,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/about-files) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/about-files?utm_source=openai))

**(High Confidence)** Use `webViewLink` for “Open in Google Drive,” and retrieve `exportLinks` or call `files.export` only after the user chooses a format. Google exposes `webViewLink` as a browser/editor link and `exportLinks` as format-specific export links. [Google for Developers, “REST Resource: files,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/reference/rest/v3/files) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files?hl=en&utm_source=openai))

**(High Confidence)** Partial downloads are not supported for exported Google Workspace documents. [Google for Developers, “Download and export files,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/manage-downloads) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-downloads?authuser=2&utm_source=openai))

**(High Confidence)** Recommended Finder actions for Workspace-native documents are: **Open in Google Drive**, **Copy Google Drive Link**, and **Export Copy…**. Do not provide “Keep Downloaded” as if a Doc/Sheet/Slide became a native editable offline file. <INFERENCE from="[Google Workspace documents are not downloadable blobs; exports are format conversions rather than native document bytes]">Representing an export as the authoritative original would create misleading edit semantics and content-version ambiguity.</INFERENCE> [Google for Developers, “Files and folders overview,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/about-files) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/about-files?utm_source=openai))

---

### 1.9 Finder badges, progress, custom actions, thumbnails, Quick Look, and Spotlight

**(High Confidence)** Implement `NSFileProviderItemDecorating` and declare decorations in the extension `Info.plist` under `NSFileProviderDecorations`. Apple supports `Badge`, `Sharing`, and `FolderBadge` categories; only the first decoration in each category is displayed. [Apple Developer Documentation, “NSFileProviderItemDecorating,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemdecorating) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemdecorating?changes=la&utm_source=openai))

**Recommended decorations**

| Decoration ID | Category | Item state | User meaning |
|---|---|---|---|
| `com.example.drive.syncing` | Badge | Uploading/downloading | Sync in progress |
| `com.example.drive.error` | Badge | Upload/download error | Needs attention |
| `com.example.drive.shared` | Sharing | Shared item | Shared with others |
| `com.example.drive.offline` | FolderBadge or Badge | Pinned root or leaf | Kept offline |
| `com.example.drive.cloudOnly` | Optional label only | Dataless/lazy | Available on demand |

**(High Confidence)** For transfer state, implement `isUploading`, `isUploaded`, `isDownloading`, `isDownloaded`, `uploadingError`, and `downloadingError` based on durable transfer state. Apple exposes these item properties as the supported File Provider status model. [Apple Developer Documentation, “NSFileProviderItemProtocol,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol?changes=__6&utm_source=openai))

**(High Confidence)** Return `Progress` from File Provider operations and observe `NSFileProviderManager.globalProgress(for: .uploading/.downloading)` in the host app. The aggregate progress exposes item counts, transferred bytes, and total bytes; Apple says the system updates it on the main queue. [Apple Developer Documentation, “globalProgress(for:),” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress(for:)) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress%28for%3A%29?language=objc&utm_source=openai))

<INSUFFICIENT_EVIDENCE>[Apple’s public documentation confirms File Provider operation progress, item transfer flags, and global aggregate progress, but does not guarantee that every Finder view will render a pie chart, progress column, or Finder status-bar text for a third-party provider. Product requirements should specify “system-native progress where Finder elects to display it,” with the menu-bar UI as the guaranteed detailed progress surface.]</INSUFFICIENT_EVIDENCE>

**(High Confidence)** Implement `NSFileProviderCustomAction` for Finder contextual actions. Actions are declared in `Info.plist`; the extension receives selected item IDs in `performAction(identifier:onItemsWithIdentifiers:completionHandler:)`. [Apple Developer Documentation, “NSFileProviderCustomAction,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidercustomaction) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidercustomaction?utm_source=openai)) [Apple Developer Documentation, “Synchronizing files using file provider extensions,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions) ([developer.apple.com](https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions?changes=lat_3_5&utm_source=openai))

**Recommended custom-action set**

```text
com.example.drive.keepDownloaded
com.example.drive.freeUpSpace
com.example.drive.copyLink
com.example.drive.openInGoogleDrive
com.example.drive.exportCopy
com.example.drive.retrySync
com.example.drive.resolveConflict
```

**(High Confidence)** Implement `NSFileProviderThumbnailing` and return image data in a format supported by Image I/O. Thumbnails should be disk-cached by `{fileID, thumbnailVersion, requestedSize}` and rate-limited separately from content transfer. [Apple Developer Documentation, “NSFileProviderThumbnailing,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderthumbnailing) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderthumbnailing?language=objc&utm_source=openai)) [Apple Developer Documentation, “fetchThumbnails,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderthumbnailing/fetchthumbnails(for:requestedsize:perthumbnailcompletionhandler:completionhandler:)) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderthumbnailing/fetchthumbnails%28for%3Arequestedsize%3Aperthumbnailcompletionhandler%3Acompletionhandler%3A%29?changes=late__8_6_8__4&utm_source=openai))

**(High Confidence)** Spotlight indexes working-set content; Apple states that the system can materialize the working set in the background so Spotlight can index it, and updates Spotlight when the provider signals working-set changes. [Apple Developer Documentation, “Synchronizing the File Provider Extension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension?utm_source=openai))

**(Medium Confidence)** For Quick Look, prioritize correct `UTType`, filename extension, materialization, and thumbnail support. <INFERENCE from="[Quick Look requires readable local content for most formats; File Provider can supply materialized contents and thumbnails]">Most binary formats can rely on system Quick Look generators once content is materialized; build a custom Quick Look extension only for proprietary formats that lack system support.</INFERENCE> [Apple Developer Documentation, “NSFileProviderThumbnailing,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderthumbnailing) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderthumbnailing?language=objc&utm_source=openai))

---

### 1.10 Menu-bar companion application and status model

**(High Confidence)** Use SwiftUI `MenuBarExtra` as the default host-app shell. Apple documents it as a persistent menu-bar control available even when the app is not active, and supports a window-style menu-bar extra for richer layouts. [Apple Developer Documentation, “MenuBarExtra,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/swiftui/menubarextra) ([developer.apple.com](https://developer.apple.com/documentation/swiftui/menubarextra?changes=_8&utm_source=openai))

**Recommended menu-bar data model**

```text
DomainStatus
- accountID
- displayName
- connectivity: online | offline | authRequired | paused | error
- remoteQuotaUsedBytes
- remoteQuotaLimitBytes
- currentDownloadBytes / totalDownloadBytes
- currentUploadBytes / totalUploadBytes
- queuedUploads
- queuedDownloads
- pendingErrors
- conflictCount
- lastSuccessfulRemoteChangePoll
- currentRateBytesPerSecond
```

**(High Confidence)** The menu-bar app should observe two sources:

1. **System aggregate transfer progress** from `globalProgress(for:)`.
2. **Durable domain state** from the shared database.

<INFERENCE from="[globalProgress aggregates transfer state; application DB contains operation-specific queue and error data]">Using both gives the UI system-aligned byte progress plus product-specific details such as Google quota, retry schedule, pin completion, conflict rows, and account health.</INFERENCE> [Apple Developer Documentation, “globalProgress(for:),” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress(for:)) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress%28for%3A%29?utm_source=openai))

**Recommended UI sections**

| UI section | Data source | Required controls |
|---|---|---|
| Overall status | `DomainStatus` | Pause all, resume all, open Finder |
| Active transfers | Transfer table + aggregate progress | Cancel/retry where safe |
| Offline roots | `offline_root` table | Add, remove, show completion |
| Storage | Drive `about` quota + local materialized bytes | Open storage controls |
| Errors | Error and pending-set table | Retry, sign in, reveal file |
| Conflicts | Conflict table | Keep local, keep remote, duplicate |
| Accounts | Registered domains | Switch, add, sign out/remove |

**(Medium Confidence)** Use `LSUIElement = true` only if the product intentionally runs without a Dock icon; Apple notes that a menu-bar-only app can be terminated if the user removes its menu-bar extra, so do not make the menu-bar extra the only means of keeping critical sync work alive. [Apple Developer Documentation, “MenuBarExtra,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/swiftui/menubarextra) ([developer.apple.com](https://developer.apple.com/documentation/swiftui/menubarextra?changes=_8&utm_source=openai))

---

### 1.11 OAuth 2.0, Keychain, Google Drive API, and synchronization engine

**(High Confidence)** Use OAuth 2.0 Authorization Code with PKCE. Google recommends PKCE for desktop applications; the PKCE verifier must be 43–128 characters, and Google recommends the `S256` challenge method. [Google for Developers, “OAuth 2.0 for iOS & Desktop Apps,” undated, accessed 2026-08-14.](https://developers.google.com/identity/protocols/oauth2/native-app) ([developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app?utm_source=openai))

**(High Confidence)** Do not embed Google authorization in `WKWebView`; Google documents that embedded user agents can produce `disallowed_useragent` errors for macOS and iOS applications. [Google for Developers, “OAuth 2.0 for iOS & Desktop Apps,” undated, accessed 2026-08-14.](https://developers.google.com/identity/protocols/oauth2/native-app) ([developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app?utm_source=openai))

**Recommended OAuth flow**

```text
Host app
  -> generate state + PKCE verifier/challenge
  -> open system browser / ASWebAuthenticationSession-style browser flow
  -> receive loopback or registered callback
  -> exchange authorization code
  -> store refresh token in shared Keychain access group
  -> store account identifier and token reference in App Group SQLite
  -> create NSFileProviderDomain
```

**(High Confidence)** Production Drive clients using sensitive or restricted scopes require Google OAuth verification; apps using restricted scopes must meet an annual security-assessment requirement. Request the narrowest viable scopes and plan verification before commercial launch. [Google for Developers, “Comply with OAuth 2.0 policies,” undated, accessed 2026-08-14.](https://developers.google.com/identity/protocols/oauth2/production-readiness/policy-compliance) ([developers.google.com](https://developers.google.com/identity/protocols/oauth2/production-readiness/policy-compliance?authuser=0&utm_source=openai)) [Google Cloud Help, “Security Assessment,” undated, accessed 2026-08-14.](https://support.google.com/cloud/answer/13465431) ([support.google.com](https://support.google.com/cloud/answer/13465431?hl=en&utm_source=openai))

#### Delta sync

**(High Confidence)** Initial and incremental Drive metadata synchronization should be:

```text
1. changes.getStartPageToken
2. Persist start token transactionally
3. changes.list(pageToken, pageSize <= 1000, supportsAllDrives = true where required)
4. Apply each change to the local metadata DB
5. If nextPageToken exists: continue
6. When exhausted: atomically persist newStartPageToken
7. Determine impacted folder(s) and working set
8. signalEnumerator(parent)
9. signalEnumerator(.workingSet), when applicable
```

Google specifies that `nextPageToken` continues pagination, `newStartPageToken` is returned only at the end of the current change list, and the maximum `pageSize` is **1,000**. [Google for Developers, “Method: changes.list,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/reference/rest/v3/changes/list) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/changes/list?utm_source=openai))

**(High Confidence)** For shared drives, use `supportsAllDrives=true`, `includeItemsFromAllDrives=true` where applicable, and retain a page-token scope per user or shared-drive change log. [Google for Developers, “Method: changes.list,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/reference/rest/v3/changes/list) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/changes/list?utm_source=openai))

#### Push notification versus polling

**(High Confidence)** Google Drive push notifications require a publicly reachable HTTPS webhook receiver. `changes.watch` has a documented maximum expiration of **604,800 seconds (one week)**; `files.watch` has a maximum of **86,400 seconds (one day)**. If no expiration is supplied, Google documents a default of **3,600 seconds**. [Google for Developers, “Notifications for resource changes,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/push) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/push?utm_source=openai))

**(High Confidence)** A desktop client cannot use Google webhooks directly without operating or procuring a public HTTPS endpoint. <INFERENCE from="[Google watch requires an HTTPS callback receiver; a local sandboxed desktop client is not normally internet-reachable]">For a client-only product, polling is the dependable baseline; for lower-latency remote-change notifications, add a small backend webhook relay that validates Google channel metadata and signals clients to run `changes.list`.</INFERENCE> [Google for Developers, “Notifications for resource changes,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/push) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/push?utm_source=openai))

#### Quotas and retry behavior

**(High Confidence)** Google’s currently documented Drive API limits are:

| Limit | Published value |
|---|---:|
| Per minute per project | 1,000,000 quota units |
| Per minute per user per project | 325,000 quota units |
| Daily project egress | 1 TB |
| `changes.list` maximum `pageSize` | 1,000 |
| Resumable upload session lifetime | One week |
| `files.update` maximum file size | 5,120 GB |

[Google for Developers, “Usage limits,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/limits) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits?utm_source=openai)) [Google for Developers, “Upload file data,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/manage-uploads) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-uploads?authuser=19&utm_source=openai)) [Google for Developers, “Method: files.update,” last updated 2026-03-20.](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/update) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/update?utm_source=openai))

**(High Confidence)** For `429`, `rateLimitExceeded`, `userRateLimitExceeded`, and transient 5xx errors, Google recommends truncated exponential backoff. Its documented example uses waits based on `min(((2^n)+random_number_milliseconds), maximum_backoff)`, where random milliseconds are at most **1,000** and a typical maximum backoff is **32 or 64 seconds**. [Google for Developers, “Usage limits,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/limits) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits?utm_source=openai))

#### Uploads and downloads

**(High Confidence)** Use resumable uploads for all nontrivial content transfers; Google recommends resumable upload for files larger than **5 MB**, unreliable connections, and generally notes that it also works for small files at the cost of one extra request. A resumable session URI expires after **one week**. [Google for Developers, “Upload file data,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/manage-uploads) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-uploads?authuser=19&utm_source=openai))

**Recommended transfer semantics**

| Operation | Drive API behavior | File Provider behavior |
|---|---|---|
| Fetch blob | `files.get` / download path, media bytes | `fetchContents` returns staging URL |
| Fetch partial blob | HTTP range where supported | Optional `NSFileProviderPartialContentFetching` |
| Upload new file | Resumable `files.create` | `createItem` |
| Upload modified file | Resumable `files.update` / `PATCH` | `modifyItem` |
| Rename / move | Metadata `files.update` | `modifyItem` fields only |
| Delete / trash | Drive delete/trash policy | `deleteItem` |
| Workspace export | `files.export` | Explicit export only |

**(High Confidence)** Apple’s partial-content protocol can reduce unnecessary downloads, but only if the consumer uses POSIX reads for part of the file; cloning the full file or reading through file coordination requests the whole file. [Apple Developer Documentation, “NSFileProviderPartialContentFetching,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderpartialcontentfetching) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderpartialcontentfetching?changes=l_1&utm_source=openai))

---

### 1.12 Conflicts, collisions, and revisions

**(High Confidence)** Separate these conditions:

| Condition | Required action |
|---|---|
| Local file name collides before remote creation | Return `filenameCollision` where appropriate |
| Local content changed while remote version differs from File Provider base version | Return or surface `localVersionConflictingWithServer`; retain local data |
| Remote change while local upload is pending | Create conflict record; do not silently overwrite |
| Rename collision caused by case differences | Compare case-insensitively |
| Google Docs export mismatch | Do not treat exported representation as original content conflict |

Apple says name collisions should be handled by giving the local item a unique filename; name comparisons should be case-insensitive. [Apple Developer Documentation, “Handling Errors with User-Driven Actions,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/handling-errors-with-user-driven-actions) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/handling-errors-with-user-driven-actions?utm_source=openai))

**(High Confidence)** Preserve a conflict copy locally rather than throwing away unsynced bytes. For example:

```text
Quarterly Plan.pdf
Quarterly Plan (Google Drive conflict - MacBook - 2026-08-14).pdf
```

<INFERENCE from="[Apple collision guidance; File Provider localVersionConflictingWithServer error; need to preserve user-authored bytes]">A conflict-copy policy is safer than last-writer-wins for a Finder-integrated client because local files may contain user changes not recoverable from Drive.</INFERENCE> [Apple Developer Documentation, “NSFileProviderError,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidererror) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidererror?changes=_2_8_1&utm_source=openai))

**(High Confidence)** Google Drive exposes a monotonically increasing file `version`, but the public `files.update` reference does not document a request parameter for “update only if current version equals X.” Do not represent read-then-write version comparison as a fully atomic remote compare-and-swap. [Google for Developers, “REST Resource: files,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/reference/rest/v3/files) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files?hl=en&utm_source=openai)) [Google for Developers, “Method: files.update,” last updated 2026-03-20.](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/update) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/update?utm_source=openai))

<INSUFFICIENT_EVIDENCE>[A public Google Drive v3 reference establishing supported `If-Match` / ETag conditional-write behavior for `files.update` was not corroborated in the reviewed primary documentation. Do not base correctness on undocumented conditional headers without a controlled integration test and written vendor confirmation.]</INSUFFICIENT_EVIDENCE>

**(High Confidence)** Drive revisions are useful for recovery, but not a complete conflict-resolution substrate for Google Docs, Sheets, and Slides: Google warns that revision lists can omit older revisions for large or frequently edited Workspace documents. [Google for Developers, “Manage file revisions,” last updated 2026-05-07.](https://developers.google.com/workspace/drive/api/guides/manage-revisions) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-revisions?utm_source=openai))

---

### 1.13 Security, sandboxing, observability, and performance

**(High Confidence)** Required entitlement categories are:

| Target | Required / likely entitlement | Purpose |
|---|---|---|
| Host app and File Provider extension | App Sandbox | Sandboxed distribution model |
| Host app and extension | `com.apple.security.application-groups` | Shared container and permitted IPC |
| Host app and extension | Keychain Sharing / `keychain-access-groups` | Shared OAuth refresh-token access |
| Host app and extension | `com.apple.security.network.client` | Outbound Drive API and OAuth requests |
| Test-only configuration | `com.apple.developer.fileprovider.testing-mode` | File Provider testing mode |

Apple documents `com.apple.security.network.client` as permitting a sandboxed app to initiate outgoing network connections. [Apple Developer Documentation, “com.apple.security.network.client,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client) ([developer.apple.com](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client?changes=_5&utm_source=openai))

**(High Confidence)** `com.apple.developer.fileprovider.testing-mode` is a testing entitlement, not a production feature entitlement. [Apple Developer Documentation, “Replicated File Provider extension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension?utm_source=openai))

**(High Confidence)** Use File Provider metrics exports during beta and production-quality validation. Apple’s metrics include usage data for materialized and dataless items, local byte totals, pinned-resident percentages, pending sets, transfer staging metrics, consistency errors, and dynamic operation errors. [Apple Developer Documentation, “Exporting file provider metrics data,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/exporting-file-provider-metrics-data) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/exporting-file-provider-metrics-data?changes=late_6&language=objc&utm_source=openai))

**Production benchmark plan — targets to measure, not published guarantees**

| Scenario | Measure | Pass condition |
|---|---|---|
| Cold root browse | Time from Finder navigation to first metadata page | Defined product SLO by test environment |
| 100,000-item hierarchy | Peak extension RSS; DB latency; enumeration recovery | No crash; bounded queue; resumable enumeration |
| 10 GB blob materialization | Peak memory; disk staging bytes; checksum verification | Streaming path; no full-file memory allocation |
| 10,000-item pin root | Completion durability after process kill / reboot | Restarts from queue without duplicate transfers |
| Network loss during upload | Resumable upload recovery | Continues from persisted upload-session state where valid |
| Remote rename during local edit | Conflict correctness | No silent data loss |
| Low disk space | Eviction / error presentation | Pinned and unsynced item safety maintained |
| OAuth revocation | Finder behavior | Item-level auth error; host app opens sign-in repair UI |

<INSUFFICIENT_EVIDENCE>[Apple does not publish a public numeric memory limit, CPU quota, callback deadline, or Finder latency SLA for macOS File Provider extension processes in the sources reviewed. Capacity decisions must be based on profiling across supported hardware and macOS releases, plus termination/relaunch fault injection.]</INSUFFICIENT_EVIDENCE>

---

### 2. What is the current state, and what is the strongest supporting evidence for it?

**(High Confidence)** The current Apple-supported macOS path is the replicated File Provider architecture. Apple’s documentation describes it as available on macOS 11 and later and explicitly instructs macOS developers not to implement the legacy `NSFileProviderExtension` class. [Apple Developer Documentation, “File Provider,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/FileProvider) ([developer.apple.com](https://developer.apple.com/documentation/FileProvider?utm_source=openai)) [Apple Developer Documentation, “NSFileProviderExtension,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileproviderextension) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileproviderextension?changes=_10_5&utm_source=openai))

**(High Confidence)** The current Google Drive API supports the required core mechanisms: OAuth PKCE, page-token change feeds, `changes.watch` webhooks, resumable uploads, export of Workspace-native documents, metadata versions, item checksums for blobs, and Drive capability metadata. [Google for Developers, “OAuth 2.0 for iOS & Desktop Apps,” undated, accessed 2026-08-14.](https://developers.google.com/identity/protocols/oauth2/native-app) ([developers.google.com](https://developers.google.com/identity/protocols/oauth2/native-app?utm_source=openai)) [Google for Developers, “Method: changes.list,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/reference/rest/v3/changes/list) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/changes/list?utm_source=openai)) [Google for Developers, “Upload file data,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/manage-uploads) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/manage-uploads?authuser=19&utm_source=openai))

**(High Confidence)** The most important operational limitation is that Google push notifications are webhook notifications, not direct macOS desktop push. A public HTTPS receiving service is necessary for real-time-ish remote change signaling. [Google for Developers, “Notifications for resource changes,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/push) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/push?utm_source=openai))

**(High Confidence)** The highest-risk product boundary is not file transfer; it is semantic mismatch: Google Drive’s blob model maps well to Finder, while Docs/Sheets/Slides, shortcuts, shared-drive permissions, and cross-device concurrent editing do not map one-to-one to a mutable POSIX file tree. <INFERENCE from="[Google’s distinction between blob files, Workspace documents, shortcuts, shared drives, and export-only behavior]">The product should deliberately narrow first-release semantics rather than pretending all Drive objects are equivalent native files.</INFERENCE> [Google for Developers, “Files and folders overview,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/about-files) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/about-files?utm_source=openai))

---

### 3. What are the contrasting viewpoints or competing evidence?

| Topic | Position A | Position B | Decision |
|---|---|---|---|
| Shared state | Shared SQLite provides durable restart-safe state | XPC gives stronger immediate request/reply semantics | Use SQLite as truth; XPC only for commands requiring replies |
| Recursive offline | App-owned BFS/queue works on all supported releases | Tahoe’s `NSFileProviderNamespacePolicy.materializeEagerly` may offer native folder policy | Use app queue now; gate Beta API behind availability and tests |
| Remote-change notification | Google webhooks reduce polling | Webhooks require public HTTPS infrastructure and renewal | Poll by default; add webhook relay only if latency justifies backend operation |
| Workspace documents | Export as `.docx/.xlsx/.pptx` for Finder editability | Exports are conversions, not native Workspace content | Present native Docs as links; exports are explicit copies |
| Conflict strategy | Last-writer-wins is operationally simple | Silent overwrite loses Finder-local edits | Use conflict copies plus user resolution |
| Multi-parent hierarchy | Google overview says My Drive can contain a file in multiple folders | `files.update` says multiple parents are no longer supported and recommends shortcuts | Treat current product semantics as single-parent plus shortcuts; integration-test account edge cases |

<CONFLICTING_EVIDENCE>[Google’s “Files and folders overview” says a My Drive file can be in multiple folders, while the current `files.update` reference states that adding files to multiple folders is no longer supported and recommends shortcuts. The latter is endpoint-specific and current; production design should use one canonical parent plus shortcut representation, but retain tests for legacy data.]</CONFLICTING_EVIDENCE> [Google for Developers, “Files and folders overview,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/about-files) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/about-files?utm_source=openai)) [Google for Developers, “Method: files.update,” last updated 2026-03-20.](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/update) ([developers.google.com](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/update?utm_source=openai))

**(High Confidence)** The strongest architectural conclusion is not “avoid shared SQLite” or “use only XPC”; it is to avoid making either process’s in-memory state authoritative. <INFERENCE from="[File Provider extension and host app have independent lifetimes; App Groups support shared containers and IPC; GRDB supports persistent database observation]">A durable operation log and transactional state model are required regardless of the selected IPC mechanism.</INFERENCE> [Apple Developer Documentation, “App Groups Entitlement,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.application-groups) ([developer.apple.com](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.application-groups?utm_source=openai)) [GRDB.swift repository, accessed 2026-08-14.](https://github.com/groue/GRDB.swift) ([github.com](https://github.com/groue/GRDB.swift?utm_source=openai))

---

### 4. What changed recently, and what is the trajectory?

**(High Confidence)** Apple’s public platform naming shifted to **macOS 26 Tahoe** in 2025, replacing the expected sequential “macOS 16” naming assumption. [Apple, September 15, 2025.](https://www.apple.com/newsroom/2025/09/new-versions-of-apples-software-platforms-are-available-today/) ([apple.com](https://www.apple.com/newsroom/2025/09/new-versions-of-apples-software-platforms-are-available-today/?utm_source=openai))

**(Medium Confidence)** The File Provider API surface is becoming more declarative for offline hierarchy behavior: `NSFileProviderNamespacePolicy`, including `materializeEagerly`, is currently documented as Beta. [Apple Developer Documentation, “NSFileProviderNamespacePolicy,” Beta documentation, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidernamespacepolicy) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidernamespacepolicy?changes=_1&utm_source=openai))

**(High Confidence)** Apple now exposes File Provider metrics export mechanisms with detailed consistency, usage, pending-set, disk, and dynamic-error data. This materially improves the ability to operate a production File Provider product using telemetry rather than Finder-only anecdotal debugging. [Apple Developer Documentation, “Exporting file provider metrics data,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/exporting-file-provider-metrics-data) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/exporting-file-provider-metrics-data?changes=late_6&language=objc&utm_source=openai))

**(High Confidence)** Google’s current Drive API documentation formalizes current quotas, webhook expiration behavior, Drive version metadata, export types, and annual assessment requirements for restricted-scope applications. [Google for Developers, “Usage limits,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/limits) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/limits?utm_source=openai)) [Google Cloud Help, “Security Assessment,” undated, accessed 2026-08-14.](https://support.google.com/cloud/answer/13465431) ([support.google.com](https://support.google.com/cloud/answer/13465431?hl=en&utm_source=openai))

**(Medium Confidence)** The trajectory is toward deeper system-owned File Provider policies and stronger operational observability, but the safe production posture remains conservative: depend only on released, non-Beta File Provider contracts; isolate Beta namespace-policy use behind feature flags; and retain the provider-owned persistent recursive-download scheduler. <INFERENCE from="[Beta namespace policy; mature replicated extension and content-policy APIs; production need for compatibility across Sonoma, Sequoia, and Tahoe]">This avoids coupling critical offline guarantees to an evolving API surface.</INFERENCE> [Apple Developer Documentation, “NSFileProviderNamespacePolicy,” Beta documentation, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/nsfileprovidernamespacepolicy) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/nsfileprovidernamespacepolicy?changes=_1&utm_source=openai))

---

## Evidence Table

| Claim | Primary Source | Publication Date | Evidence Type | URL |
|---|---|---|---|---|
| Replicated File Provider is the macOS implementation path; legacy `NSFileProviderExtension` should not be used on macOS | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official SDK documentation | https://developer.apple.com/documentation/fileprovider/nsfileproviderextension |
| System manages local replica, dataless items, materialized items, and working set concepts | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official SDK documentation | https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension |
| Domains partition accounts and create independent extension instances | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official SDK documentation | https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain |
| Add/remove domain lifecycle and macOS preservation behavior | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary sample/documentation | https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions |
| `signalEnumerator` and working-set update behavior | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official SDK documentation | https://developer.apple.com/documentation/fileprovider/tracking-your-file-provider-s-changes |
| `evictItem`, `requestDownloadForItem`, materialized/pending enumerators | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official SDK reference | https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager |
| Content policies for eager/lazy/evict-on-update behavior | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official SDK reference | https://developer.apple.com/documentation/fileprovider/nsfileprovidercontentpolicy |
| Beta folder namespace materialization policy | Apple Developer Documentation | Beta; accessed 2026-08-14 | Primary official SDK reference | https://developer.apple.com/documentation/fileprovider/nsfileprovidernamespacepolicy |
| Finder decorations and badge categories | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official SDK reference | https://developer.apple.com/documentation/fileprovider/nsfileprovideritemdecorating |
| Custom Finder context actions | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official SDK reference | https://developer.apple.com/documentation/fileprovider/nsfileprovidercustomaction |
| Aggregate File Provider transfer progress | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official SDK reference | https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress(for:) |
| File Provider item transfer/error states | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official SDK reference | https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol |
| File Provider metrics and pending-set telemetry | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official SDK documentation | https://developer.apple.com/documentation/fileprovider/exporting-file-provider-metrics-data |
| App Groups shared containers, IPC, and Keychain relationship | Apple Developer Documentation | Undated; accessed 2026-08-14 | Primary official entitlement documentation | https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.application-groups |
| OAuth PKCE requirements and macOS browser restrictions | Google for Developers | Undated; accessed 2026-08-14 | Primary vendor protocol documentation | https://developers.google.com/identity/protocols/oauth2/native-app |
| Drive change-token and pagination schema | Google for Developers | Undated; accessed 2026-08-14 | Primary API reference | https://developers.google.com/workspace/drive/api/reference/rest/v3/changes/list |
| Current Drive API quota values and exponential-backoff formula | Google for Developers | Undated; accessed 2026-08-14 | Primary vendor operational documentation | https://developers.google.com/workspace/drive/api/guides/limits |
| Resumable-upload recommendations and one-week session expiry | Google for Developers | Undated; accessed 2026-08-14 | Primary vendor API documentation | https://developers.google.com/workspace/drive/api/guides/manage-uploads |
| Drive webhook requirements and expiration ceilings | Google for Developers | Undated; accessed 2026-08-14 | Primary vendor API documentation | https://developers.google.com/workspace/drive/api/guides/push |
| Workspace document / blob / shortcut distinction | Google for Developers | Undated; accessed 2026-08-14 | Primary vendor API documentation | https://developers.google.com/workspace/drive/api/guides/about-files |
| Workspace export formats | Google for Developers | Last updated 2026-04-20 | Primary vendor API documentation | https://developers.google.com/workspace/drive/api/guides/ref-export-formats |
| File version, MD5, `webViewLink`, `exportLinks`, capabilities | Google for Developers | Undated; accessed 2026-08-14 | Primary API reference | https://developers.google.com/workspace/drive/api/reference/rest/v3/files |
| Restricted-scope verification and annual assessment requirement | Google Cloud Help | Undated; accessed 2026-08-14 | Primary vendor policy documentation | https://support.google.com/cloud/answer/13465431 |
| Tahoe is macOS 26 and released September 15, 2025 | Apple | September 15, 2025 | Primary vendor release announcement | https://www.apple.com/newsroom/2025/09/new-versions-of-apples-software-platforms-are-available-today/ |
| GRDB WAL/concurrency and app-extension database sharing guidance | GRDB.swift maintainers | Repository current as accessed 2026-08-14 | Primary project repository/documentation | https://github.com/groue/GRDB.swift |

---

## Knowledge Gaps

### Apple platform constraints

<MISSING_DATA>[Public numeric memory caps, CPU quotas, File Provider callback deadlines, and Finder rendering guarantees for macOS 14/15/26 File Provider extension processes were sought but were not found in Apple’s public documentation. Needed: an Apple DTS response, WWDC engineering guidance, or controlled profiling across release hardware.]</MISSING_DATA>

<MISSING_DATA>[A public Apple contract guaranteeing Finder-specific pie-chart progress, status-bar strings, or a particular transfer-progress presentation for third-party File Providers was sought but unavailable. Needed: an explicit Finder/File Provider UI rendering contract from Apple.]</MISSING_DATA>

### Google Drive consistency semantics

<INSUFFICIENT_EVIDENCE>[Public Drive v3 documentation establishing conditional `If-Match` or equivalent atomic optimistic concurrency for `files.update` was not corroborated. Needed: authoritative Google HTTP conditional-request documentation specific to Drive v3 file updates, or support confirmation.]</INSUFFICIENT_EVIDENCE>

<CONFLICTING_EVIDENCE>[Google’s general Drive hierarchy overview describes multiple My Drive parents, while the current `files.update` documentation states that adding multiple parents is no longer supported and recommends shortcuts. Needed: a current canonical migration/compatibility statement from Google.]</CONFLICTING_EVIDENCE>

### Product and operations

<MISSING_DATA>[The business requirement for remote-change freshness—seconds, minutes, or eventual-on-open—is unspecified. Needed: a product latency SLO. This determines whether polling is sufficient or a webhook relay backend is justified.]</MISSING_DATA>

<MISSING_DATA>[The intended distribution channel—Mac App Store, notarized direct distribution, managed enterprise deployment, or all three—is unspecified. Needed: distribution decision and entitlement-review plan.]</MISSING_DATA>

<MISSING_DATA>[Required Google Drive scope set is unspecified. Needed: a feature-to-scope matrix to determine whether the product can use narrow scopes or requires restricted full-drive scopes and annual security assessment.]</MISSING_DATA>

---

## Recommended Next Steps

1. **Build a File Provider vertical-slice prototype before implementing the full Drive sync engine.**  
   **Rationale:** Validate domain registration, root/working-set enumeration, `fetchContents`, local edit callbacks, eviction, Finder badges, custom actions, and extension relaunch behavior on macOS 14, 15, and 26. This de-risks the Apple integration that cannot be replicated in a normal app process.

2. **Create a durable SQLite state-machine specification and migration plan.**  
   **Rationale:** Define transfer states, idempotency keys, page-token transactions, pin-root states, retry schedules, account removal states, and conflict records before writing API code. The database is the synchronization recovery boundary.

3. **Run a Google Drive semantics spike focused on edge cases.**  
   **Rationale:** Test shared drives, shortcuts, restricted downloads, rename/move behavior, remote changes during local writes, Drive version changes, API conflict behavior, Workspace exports, and OAuth scope approval. Resolve the multi-parent and conditional-write uncertainties empirically.

4. **Decide remote-change latency SLA and backend posture.**  
   **Rationale:** If “near real time” means under several minutes while the Finder extension is idle, build and operate a webhook relay; otherwise use adaptive polling plus `changes.list`. Google webhooks require a public HTTPS receiver and recurring channel renewal. [Google for Developers, “Notifications for resource changes,” undated, accessed 2026-08-14.](https://developers.google.com/workspace/drive/api/guides/push) ([developers.google.com](https://developers.google.com/workspace/drive/api/guides/push?utm_source=openai))

5. **Establish an operational test matrix and telemetry pipeline before beta.**  
   **Rationale:** Validate low-disk behavior, cold-start enumeration, large recursive pins, interrupted uploads, OAuth revocation, atomic saves, remote conflicts, and domain removal. Integrate Apple File Provider usage, consistency, and dynamic-error reports into release readiness. [Apple Developer Documentation, “Exporting file provider metrics data,” undated, accessed 2026-08-14.](https://developer.apple.com/documentation/fileprovider/exporting-file-provider-metrics-data) ([developer.apple.com](https://developer.apple.com/documentation/fileprovider/exporting-file-provider-metrics-data?changes=late_6&language=objc&utm_source=openai))

## Sources

- [NSFileProviderExtension | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileproviderextension?changes=_10_5&utm_source=openai)
- [Replicated File Provider extension | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension?utm_source=openai)
- [App Groups Entitlement | Apple Developer Documentation](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.application-groups?utm_source=openai)
- [NSFileProviderDomain | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileproviderdomain?changes=_4&utm_source=openai)
- [Synchronizing files using file provider extensions | Apple Developer Documentation](https://developer.apple.com/documentation/FileProvider/synchronizing-files-using-file-provider-extensions?changes=lat_3_5&utm_source=openai)
- [NSFileProviderContentPolicy | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileprovidercontentpolicy?changes=_2___8_8&utm_source=openai)
- [NSFileProviderManager | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager?changes=_2_8_1&utm_source=openai)
- [globalProgressForKind: | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress%28for%3A%29?language=objc&utm_source=openai)
- [NSFileProviderItemProtocol | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol?changes=__6&utm_source=openai)
- [Files and folders overview  |  Google Drive  |  Google for Developers](https://developers.google.com/workspace/drive/api/guides/about-files?utm_source=openai)
- [Export MIME types for Google Workspace documents  |  Google Drive  |  Google for Developers](https://developers.google.com/workspace/drive/api/guides/ref-export-formats?authuser=2&utm_source=openai)
- [Method: changes.list  |  Google Drive  |  Google for Developers](https://developers.google.com/workspace/drive/api/reference/rest/v3/changes/list?utm_source=openai)
- [Usage limits  |  Google Drive  |  Google for Developers](https://developers.google.com/workspace/drive/api/guides/limits?utm_source=openai)
- [New versions of Apple’s software platforms are available today - Apple](https://www.apple.com/newsroom/2025/09/new-versions-of-apples-software-platforms-are-available-today/?utm_source=openai)
- [File Provider | Apple Developer Documentation](https://developer.apple.com/documentation/FileProvider?utm_source=openai)
- [Keychain Access Groups Entitlement | Apple Developer Documentation](https://developer.apple.com/documentation/BundleResources/Entitlements/keychain-access-groups?changes=_3_3&utm_source=openai)
- [GitHub - groue/GRDB.swift: A toolkit for SQLite databases, with a focus on application developmen...](https://github.com/groue/GRDB.swift?utm_source=openai)
- [GRDB.swift/Documentation/WhyAdoptGRDB.md at master · groue/GRDB.swift · GitHub](https://github.com/groue/GRDB.swift/blob/master/Documentation/WhyAdoptGRDB.md?utm_source=openai)
- [XPC | Apple Developer Documentation](https://developer.apple.com/documentation/foundation/xpc?changes=_8%2C_8&utm_source=openai)
- [NSFileProviderService | Apple Developer Documentation](https://developer.apple.com/documentation/foundation/nsfileproviderservice?changes=_5&utm_source=openai)
- [addDomain:completionHandler: | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/2890934-adddomain?changes=lat_3_1_4_6_1_1&language=objc&utm_source=openai)
- [Tracking Your File Provider’s Changes | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/tracking-your-file-provider-s-changes?utm_source=openai)
- [Synchronizing the File Provider Extension | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension?utm_source=openai)
- [NSFileProviderItemVersion | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemversion?utm_source=openai)
- [REST Resource: files  |  Google Drive  |  Google for Developers](https://developers.google.com/workspace/drive/api/reference/rest/v3/files?hl=en&utm_source=openai)
- [REST Resource: files  |  Google Drive  |  Google for Developers](https://developers.google.com/workspace/drive/api/reference/rest/v3/files?authuser=4&utm_source=openai)
- [NSFileProviderReplicatedExtension | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension?changes=_8_6&utm_source=openai)
- [Files and directories | Apple Developer Documentation](https://developer.apple.com/documentation/technologyoverviews/files-and-directories?utm_source=openai)
- [requestDownloadForItemWithIdentifier:requestedRange:completionHandler: | Apple Developer Document...](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/requestdownloadforitemwithidentifier%3Arequestedrange%3Acompletionhandler%3A?language=objc&utm_source=openai)
- [NSFileProviderError | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileprovidererror?changes=_2_8_1&utm_source=openai)
- [NSFileProviderNamespacePolicy | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileprovidernamespacepolicy?changes=_1&utm_source=openai)
- [Download and export files  |  Google Drive  |  Google for Developers](https://developers.google.com/workspace/drive/api/guides/manage-downloads?authuser=2&utm_source=openai)
- [NSFileProviderItemDecorating | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemdecorating?changes=la&utm_source=openai)
- [NSFileProviderCustomAction | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileprovidercustomaction?utm_source=openai)
- [NSFileProviderThumbnailing | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileproviderthumbnailing?language=objc&utm_source=openai)
- [fetchThumbnails(for:requestedSize:perThumbnailCompletionHandler:completionHandler:) | Apple Devel...](https://developer.apple.com/documentation/fileprovider/nsfileproviderthumbnailing/fetchthumbnails%28for%3Arequestedsize%3Aperthumbnailcompletionhandler%3Acompletionhandler%3A%29?changes=late__8_6_8__4&utm_source=openai)
- [MenuBarExtra | Apple Developer Documentation](https://developer.apple.com/documentation/swiftui/menubarextra?changes=_8&utm_source=openai)
- [globalProgress(for:) | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress%28for%3A%29?utm_source=openai)
- [OAuth 2.0 for iOS & Desktop Apps  |  Google for Developers](https://developers.google.com/identity/protocols/oauth2/native-app?utm_source=openai)
- [Comply with OAuth 2.0 policies  |  App verification to use Google Authorization APIs  |  Google f...](https://developers.google.com/identity/protocols/oauth2/production-readiness/policy-compliance?authuser=0&utm_source=openai)
- [Security Assessment - Google Cloud Platform Console Help](https://support.google.com/cloud/answer/13465431?hl=en&utm_source=openai)
- [Notifications for resource changes  |  Google Drive  |  Google for Developers](https://developers.google.com/workspace/drive/api/guides/push?utm_source=openai)
- [Upload file data  |  Google Drive  |  Google for Developers](https://developers.google.com/workspace/drive/api/guides/manage-uploads?authuser=19&utm_source=openai)
- [Method: files.update  |  Google Drive  |  Google for Developers](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/update?utm_source=openai)
- [NSFileProviderPartialContentFetching | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/nsfileproviderpartialcontentfetching?changes=l_1&utm_source=openai)
- [Handling Errors with User-Driven Actions | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/handling-errors-with-user-driven-actions?utm_source=openai)
- [Manage file revisions  |  Google Drive  |  Google for Developers](https://developers.google.com/workspace/drive/api/guides/manage-revisions?utm_source=openai)
- [com.apple.security.network.client | Apple Developer Documentation](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client?changes=_5&utm_source=openai)
- [Exporting file provider metrics data | Apple Developer Documentation](https://developer.apple.com/documentation/fileprovider/exporting-file-provider-metrics-data?changes=late_6&language=objc&utm_source=openai)
