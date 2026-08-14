# spec-SCR-0001 — The durable store both processes share

**Status:** In Review · **Surface:** macos · **Pipeline:** native / logic-only · **Priority:** P0
**Plan:** `docs/plans/plan-SCR-0001.md` · **Spike:** `docs/spikes/SCR-0001-wal-spike.md`
**Brief:** `docs/features-to-triage/consumed/SCR-sync-state-store.md`
**Mock:** none (no user-facing surface; this feature ships no UI)

## Summary

A SQLite database in the shared App Group container, plus the Swift access layer over it, holding
every piece of state the sync engine may not keep in memory: item metadata, Drive page tokens,
the transfer queue, the pin set, conflict records, error rows, and a host→extension command queue.
It also fixes the ownership rule — which process writes what — and it opens with a spike that
settles empirically whether a shared WAL database across the App Group is viable at all, because
the panel disagreed about that and nothing else in the build can be layered on an unverified
answer.

## Context & evidence

- Host app and File Provider extension are **independent processes with independent lifetimes**;
  neither may hold essential state only in memory, and the host may not be running when Finder
  invokes the extension (`openai-gpt56.md` §1.2, High Confidence, citing Apple's
  `NSFileProviderDomain` reference). This is the whole reason the feature exists.
- The ownership table this spec implements is `openai-gpt56.md` §1.2: extension owns File Provider
  callbacks, transfer execution, remote-change ingestion and version mapping; host owns login,
  domain add/remove, status rendering and **durable user-intent commands**; shared SQLite owns item
  metadata, page tokens, transfer rows, pin roots, the command queue, error rows and conflict
  records; Keychain owns refresh tokens and **the shared DB owns no OAuth secrets**.
- "Single logical writer" discipline — extension writes sync state, host writes only intent
  commands such as `pinRoot` / `unpinRoot` / `retryTransfer` — is
  `openai-gpt56.md` §1.2 at **Medium Confidence**, and is explicitly an INFERENCE there, not an
  Apple statement.
- **"The extension" is not one process.** The same `openai-gpt56.md` §1.2 paragraph states, at High
  Confidence, that *"a File Provider extension instance is created per domain"*. With one database
  file for all domains (Assumption 3), the concurrent-writer set is therefore one host process plus
  **N extension instances, one per signed-in Google account** — not two processes. "Single logical
  writer" is a statement about *which role* writes which tables, and carries no implication that
  only one OS process writes at a time. Every requirement, spike and acceptance criterion below is
  written against N ≥ 2 extension writers.
- **The contested point.** `gemini.md` §1 calls shared SQLite (GRDB) across the App Group "the
  industry standard" and supplies a WAL tuning table (`journal_mode=WAL`, `synchronous=NORMAL`,
  `BEGIN IMMEDIATE`, PASSIVE/TRUNCATE checkpointing). `claude-local.md` §1.3 returns
  **INSUFFICIENT_EVIDENCE**: no Apple documentation or first-party benchmark establishes that
  SQLite WAL is safe and performant across a File Provider extension and its host on macOS, and
  Nextcloud ships XPC for control messaging rather than a shared database — weak evidence against
  the pattern on the hot path. `claude-local.md` §1.3 also records the concrete mechanic: WAL
  across sandboxed processes needs the `-shm` file and **write access to the directory, not
  just the file** — a sandbox-mediated condition, which is why the spike and AC4 cannot be
  satisfied by unsandboxed processes. `SYNTHESIS.md` lists this as disagreement 3 and says
  "resolve empirically".
- **Unbounded `-wal` growth is the named failure mode.** `gemini.md` §1 reports a `-wal` file
  reaching 7 GB, and separately asserts that macOS throttles **background inactive applications** to
  ~24.86 KB/sec of sustained writes and force-kills an extension that exceeds it via a WAL "write
  storm". The two claims have different, and both weak, provenance, and the difference matters:
  - the 7 GB figure is the only one with an Evidence Table row in `gemini.md`, and that row is
    community-forum sourced (StackOverflow, Nov 2013; a Cursor forum thread, May 2026);
  - the ~24.86 KB/sec throttle has **no Evidence Table row at all**. Its inline `[cite: 15]`
    resolves to an unattributed `vertexaisearch` grounding redirect with no named publisher or date,
    so it is weaker than a forum post, not equal to one.

  `SYNTHESIS.md` rates this backend "Mixed". Neither number is designed to here; both are hazards to
  bound by our own measurement. Note also that gemini scopes the throttle to *background inactive
  applications*, and whether a `fileproviderd`-hosted extension servicing a Finder request is ever
  in that state is itself unestablished (carried in Open questions).
- **No published limits to design against.** `openai-gpt56.md` §1.13 returns INSUFFICIENT_EVIDENCE
  for any public memory limit, CPU quota or callback deadline for File Provider extensions;
  `SYNTHESIS.md` ("What nobody knows") says the widely-cited 20 MB figure is iOS-scoped and Apple's
  DTS declined to confirm it, and advises designing as though a limit exists: paginate every
  enumeration, stream to disk, keep durable state in SQLite. Every threshold below is therefore a
  product-set target measured on the dev machine, not a platform guarantee.
- **The store must serve the product's asymmetry.** `evictItem` on a directory recurses; there is
  no bulk download primitive (`SYNTHESIS.md`, `DESIGN.md` "The asymmetry"). So the pin set is a
  durable commitment record that survives restart, and eviction reports *partial* success with
  named blockers — both require rows here.
- **Failure classification is a design requirement, not a nicety.** `DESIGN.md` (Writing): three of
  the four failure classes — rate limiting, automatic eviction, offline — are normal operation, and
  presenting them as errors generates support load for a system working correctly. The error row
  therefore carries a class, not just a message.

## Requirements

1. **Spike first, and gate on it.** Before the access layer is built out, run a spike that exercises
   a WAL database in the App Group container concurrently from **three sandboxed, App-Group-entitled
   processes of this team** — one host-role and two extension-role, matching the per-domain instance
   count of a two-account install — and record a written verdict at
   `docs/spikes/SCR-0001-wal-spike.md`: shared WAL viable, or fall back to R20. The verdict names the
   macOS build, the hardware, the measured numbers behind it, and the date. The spike must cover
   concurrent reads during a write, writer serialization across the three processes, `-shm` creation
   and visibility from a process that did not create it, and survival of a `SIGKILL` on a writer
   mid-transaction. The spike processes must be **signed, sandboxed and carrying
   `com.apple.security.application-groups`**; an unsandboxed helper writing to a plain temp directory
   does not exercise the mechanic under test (`claude-local.md` §1.3 — sandbox-mediated directory
   write access for `-shm`) and cannot produce a verdict.
2. **Location (shared-WAL branch).** On the R1-viable branch: the database, its `-wal` and its `-shm`
   live in a single directory inside the App Group container shared by host and every extension
   instance, with all targets holding `com.apple.security.application-groups` and write access to
   that **directory** (`claude-local.md` §1.3), and no sync state lives in any target's private
   container. On the R20 fallback branch each process owns a store in its own container by
   construction; the invariant that survives both branches is that **no state is authoritative only
   in memory**, and that credential material never lands in any store (R16).
3. **Connection configuration.** Every connection opens with `journal_mode=WAL`,
   `synchronous=NORMAL`, `foreign_keys=ON`, a non-zero `busy_timeout`, and an explicit
   `wal_autocheckpoint`; every write transaction begins `BEGIN IMMEDIATE` (`gemini.md` §1 tuning
   table). The chosen values are constants in one place, not scattered at call sites. `NORMAL` is a
   deliberate durability trade: in WAL mode it survives process termination — which is what AC3
   asserts — but a kernel panic or power loss may lose the most recent commits. The store therefore
   treats Drive as the recovering authority for anything lost that way (SCR-0014), and no requirement
   here may be read as promising commit durability across an OS crash.
4. **Writer discipline.** Only extension-role handles write the sync-state tables (items, anchors,
   transfers, pins, conflicts, errors); the host-role handle writes only the command table and
   reaches every other table through read APIs. This is a discipline over *roles*, not over
   processes: with an extension instance per domain (Context & evidence), several extension-role
   writers run at once, so every sync-state write is domain-scoped and each state transition goes
   through one transaction coordinator in shared code (`openai-gpt56.md` §1.2). The access layer
   enforces the role split in the type system: the host-role handle has no write member for
   sync-state tables to call.

4a. **`purgeDomain(_:)` is the one documented exception, and it is not a bare `DELETE`.**
   **Delivered by SCR-0004's build** (`HostStore.purgeDomain`, `Tests/SyncStoreTests/DomainPurgeTests.swift`):
   the tombstone is a `domain_tombstones` table in the v1 head schema, consulted by a
   `BEFORE INSERT`/`BEFORE UPDATE` trigger on every R4 sync-state table rather than by a Swift check
   in the coordinator — the coordinator receives an opaque closure and never learns the domain of a
   write, and several `ExtensionStoring` members carry no domain at all. The rejection is still
   translated into `StoreError.domainTombstoned` by the coordinator, which is the runtime path this
   clause asks for. SCR-0004
   clause 16 needs it: after `removeDomain` no extension instance remains to delete that domain's
   rows, clause 2 mints a fresh UUID at the next sign-in, and without a host purge a
   removed-and-re-added 100,000-item account leaves a permanent 100,000-row corpse that an
   account-record-only assertion stays green over. The *reason* is sound. The naive form is not, on
   two counts, and both were caught by out-of-family review of this spec:

   - **`removeDomain` returning does not mean the extension has exited.** Apple calls `invalidate()`
     "just before terminating your extension process", so in-flight `createItem` / `modifyItem` /
     delta-apply callbacks can still commit afterwards. A `DELETE` racing a dying writer either
     blocks on `BEGIN IMMEDIATE` until that writer commits — and is then followed by its inserts — or
     completes and is followed by them anyway. "No extension can be racing it" is not a property of
     `removeDomain` and nothing may be built on it.
   - **One `DELETE` over 100k rows is a very large write transaction**, which is exactly the `-wal`
     growth mode R15 exists to prevent. The purge would produce the multi-GB WAL this spec is about.

   The safe form, all six parts required:

   1. **A durable tombstone, written first and host-legal.** `purgeDomain` begins by inserting
      `(domain_id, purged_at)` into a `domain_tombstones` table that the transaction coordinator
      consults on **every** sync-state write; a write to a tombstoned domain is rejected through the
      same runtime path AC9 already requires. The tombstone outlives the delete, so a late insert
      cannot resurrect the corpse. A new sign-in mints a new UUID, so it never blocks the next account.
   2. **Batched domain-scoped deletes**, each its own short `BEGIN IMMEDIATE`, never one transaction
      spanning the domain. A `TRUNCATE` checkpoint after the last chunk.
   3. **Tombstone before `removeDomain`, deletes after it.** SCR-0004 calls `purgeDomain` at both
      points; a remove-then-purge order alone leaves the entire teardown window uncovered.
   4. **AC9 carve-out in the type system:** the host-role handle exposes `purgeDomain` and no other
      sync-state write. The compile-fail fixture still covers `insertItem`.
   5. **Callable from SCR-0004 clause 21a (orphan remove) as well as clause 16**, or the orphan path
      leaves the same corpse. **Never on sign-out** (clause 16a) — the account keeps its rows.
   6. **An explicit, written exception to R15**, not an implicit one: purge may issue many short
      deletes in sequence; it may not hold one transaction open across the domain.

   New AC: with rows for domains A and B and an extension-role writer still committing A's items,
   `purgeDomain(A)` ends with zero A rows **and** a tombstone that rejects a subsequent A insert,
   while B is untouched.
5. **`items`.** Keyed by the Drive `fileId` as the stable identity — never a path
   (`SYNTHESIS.md`). Carries parent id, name, mime type, remote modified time, remote size,
   Drive `version`, a content-version token, trashed/shortcut flags, a
   `is_workspace_doc` flag, and cached local state (`is_materialized`, `local_bytes`). The local
   columns are a cache of what macOS is authoritative about, and are labelled as such in the schema
   comment.
6. **Blob-only checksum columns.** `md5_checksum` and `sha256_checksum` are nullable and are
   **null for every Workspace-native document** — Docs Editors files carry no `md5Checksum`
   ("only applicable to files with binary content"), no `sha256Checksum` (excluded for "Docs Editors
   or shortcut files") and no `headRevisionId` ("currently only available for files with binary
   content"), all quoted from the Drive v3 `files` reference in `claude-local.md` §2.4 and its
   Evidence Table. (`openai-gpt56.md` §1.5 states only the narrower point that `md5Checksum` applies
   to binary content; it is not the source for the three-way absence.) No code path may treat a null
   checksum as a corruption signal.
7. **`sync_anchors`.** One row per domain per enumerator scope, storing the serialised Drive
   `startPageToken` as the File Provider sync anchor (`claude-local.md` §1.4), with the time it was
   obtained and a validity flag so an expired token can be marked rather than deleted.
8. **`transfers`.** A durable bounded work queue: direction (upload/download), Drive `fileId`,
   requested content version, byte progress, resumable-upload session URI and its expiry, attempt
   count, next-attempt time, state, and a claim lease (owner id + heartbeat time). The session-URI
   expiry column exists because a Drive resumable-upload session URI expires after about a week
   (`SYNTHESIS.md`, "Drive economics"). A partial unique index on
   `(fileId, direction, requested_version)` over non-terminal rows makes a duplicate in-flight
   transfer impossible to insert.
9. **Lease reclaim.** A row whose lease heartbeat is older than the lease timeout returns to
   `pending` on the next queue scan, so an extension killed mid-transfer resumes rather than
   stranding work.
10. **`pins`.** Pin roots recorded by `fileId` with the time pinned and the requesting account, plus
    a membership representation that lets a descendant be attributed to its pin root. The pin set is
    the durable record of a commitment that must survive reboot (`DESIGN.md`, "Keep Offline is a
    tracked commitment").
11. **`conflicts`.** One row per conflict carrying both surviving sides — local and remote item
    references, discovery time, and resolution state. The schema has no representation for
    "resolved by discarding a side" (`DESIGN.md`: both versions survive; the user deletes one).
12. **`errors`.** Every row carries a machine-readable `class` distinguishing a genuine fault from
    normal operation, with rate limiting, automatic eviction and offline representable as
    non-faults (`DESIGN.md`, Writing). Rows carry the affected `fileId` where one applies, a
    first-seen and last-seen time, and an occurrence count so a repeating condition is one row.
13. **`commands`.** The host's durable-intent queue: command name, JSON payload, enqueued time,
    state, and the extension's acknowledgement. `pinRoot`, `unpinRoot` and
    `retryTransfer` are representable (`openai-gpt56.md` §1.2). This list also carried
    `pauseDomain` / `resumeDomain` until 2026-08-15; SCR-0008's review moved pause and resume onto
    `disconnect(reason:options:)` / `reconnect()`, which are host to system and need no running
    extension, so the two names were removed from the vocabulary rather than left stale. Commands
    are records of intent, not
    RPC — a command enqueued while the extension is not running is executed when it next runs.
    *Scope note:* the brief's "What" does not enumerate a command queue. It is added deliberately
    because the brief's second open question makes the host's write surface part of the ownership
    rule, and the `openai-gpt56.md` §1.2 ownership table places the command queue in shared SQLite.
    This spec owns the table, its schema and its enqueue/ack transitions; **it does not own the
    semantics of any command**, which belong to the features that execute them (SCR-0008, SCR-0019).
14. **Migrations.** Schema version is tracked in the database; migrations run forward only, in
    order, inside a transaction, from an empty database and from every previously released version.
    A migration that fails leaves the database at its prior version.
15. **WAL bound.** The access layer keeps the `-wal` file bounded under sustained writes via
    `wal_autocheckpoint` plus an explicit checkpoint on quiescence, and long-lived write
    transactions are prohibited — writes are short and committed, never held open across a File
    Provider callback (`gemini.md` §1). "Quiescence" is a named, testable trigger: no write has been
    committed through the access layer for the configured quiescence interval.
16. **No credential material.** No table, column or index holds an OAuth access token, refresh
    token, client secret or authorization code. Credentials live only in the Keychain
    (`openai-gpt56.md` §1.2 ownership table).
17. **Pin occupancy in one query.** A single query answers "what is pinned and what does it
    occupy", returning each pin root with its item count and summed resident local bytes.
18. **Observation is a hint, not truth.** The access layer exposes (a) a change-observation API over
    the store and (b) a coalesced app-group notification emitted after a committed write, and it
    documents that a missed notification is expected — consumers must be correct under a polling
    fallback, and no correctness decision may be made on a notification alone (`openai-gpt56.md`
    §1.2 IPC table). *Scope boundary:* this spec ships the observation API and the notification, and
    the statement that consumers may not trust it. Which consumer polls, how often, and how the UI
    refreshes belong to SCR-0008 and are out of scope here.
19. **Scale.** Schema and indices support a 100,000-item domain with paginated reads: every
    enumeration-facing read is bounded by a page size and an ordering key, and no API returns an
    unbounded row set (`SYNTHESIS.md`, "design as though a memory limit exists"; the 100,000-item
    figure is the benchmark scenario in `openai-gpt56.md` §1.13, whose pass condition is "no crash;
    bounded queue; resumable enumeration" rather than a published platform number).
20. **Fallback shape.** If the spike (R1) finds shared WAL unsafe, the same access-layer API is
    served by a per-process store with an XPC control plane for cross-process reads and commands
    (the shape Nextcloud ships, `claude-local.md` §1.3). Callers of the access layer are unchanged;
    only its implementation and the transport differ.

## Schema keys must start with the domain — and the shipped v1 schema does not

**This is a defect in merged code, found by out-of-family review on 2026-08-15, and it must be fixed
before anything writes real data.**

Drive `fileId` is unique per *resource*, not per *account*. SCR-0004 AC2 has two accounts mounted at
once, and SCR-0005 clause 2 enumerates Shared Drives beneath each account's root — so **two signed-in
accounts that are both members of the same Shared Drive see the same `fileId`**. A primary key on
`fileId` alone makes the second account's insert either a constraint violation or a silent overwrite
of the first account's row. SCR-0005's item identifiers are already
`gdrive:<domainUUID>:<driveId-or-myDrive>:<googleFileId>`, so the store key must be at least
`(domain_id, file_id)`.

What v1 actually shipped (`apps/macos/Sources/SyncStore/Migrations.swift`, read 2026-08-15):

- `items` — `PRIMARY KEY (file_id)`, with `domain_id` present as an ordinary column.
- `pins` — `PRIMARY KEY (file_id)`, same shape.
- `pin_membership` — `PRIMARY KEY (pin_root_id, file_id)`, no domain.

This spec's own Risks section predicted the failure as "nothing stops two extension instances from
writing the same domain-scoped row if a domain column is ever forgotten". The column was **not**
forgotten — it is right there on both tables. The *key* was. That is why a reviewer reading the
requirements found it and a test did not: AC1 checks a head schema and a version number, and a
version-number-only migration test passes a `fileId`-only primary key without complaint.

**Required keys:**

- `items`: `PRIMARY KEY (domain_id, file_id)`, and store `drive_id` too — SCR-0005's identifier is
  not reconstructible without it.
- `transfers`: partial unique index on `(domain_id, file_id, direction, requested_version)` over
  non-terminal rows, **plus** a separate identity for rows that have no Drive `fileId` yet, because a
  `createItem` has none until it returns (SCR-0007 clause 21a's `item_identifier`).
- `errors`: unique on `(domain_id, file_id, class)` — one row per condition per domain.
- `commands`: `domain_id` **required**. With one extension instance per domain, a command that names
  no domain is unroutable: `pinRoot` and `retryTransfer` cannot be executed by "the" extension.
- `pins` and `pin_membership`: keyed by domain as well; `pins` keeps its requesting-account column.

AC1 must enumerate these keys rather than assert a version number.

**Timing.** Nothing has written production data yet, so this is a migration edit and not a data
migration — but only until SCR-0005 populates `items`. It is therefore a prerequisite of SCR-0005,
not a cleanup after it.

## Everything other specs need from this schema, in one place

Downstream specs have repeatedly assumed a column or table this schema does not have, and the
pattern is consistent: the downstream spec's own acceptance criteria cannot see the gap, because
"field absent" and "feature has nothing to show" are indistinguishable from inside it. Three shipped
that way before review caught them. **This is the list to build against; a spec needing anything else
adds it here rather than assuming it.**

| Addition | Required by | What breaks without it |
|---|---|---|
| `PRIMARY KEY (domain_id, file_id)` on `items` and `pins`; domain in `pin_membership` | SCR-0004 AC2, SCR-0005 | two accounts in one shared drive collide — see the section above |
| `drive_id` on `items` | SCR-0005 clause 3 | the item identifier is not reconstructible |
| `resourceKey` on `items` | SCR-0011 clauses 18, 22 | link-shared export fails and shortcut resolution 404s, while open-in-browser keeps working |
| `webViewLink` on `items` | SCR-0010 R9, SCR-0011 clause 22 | Copy Drive Link / Open in Drive need a network call, breaking R20's no-blocking-I/O rule |
| `thumbnailLink`, `thumbnailVersion`, `hasThumbnail` on `items` | SCR-0012 R3 | **every item reads as "no thumbnail"** and Finder shows no previews at all |
| `shared`, `ownedByMe` on `items` | SCR-0009 Q1 | the Sharing decoration cannot be computed |
| A working-set membership table with a **reason** column | SCR-0005 clause 20 | membership cannot be "remove when no reason remains", so SCR-0019 / SCR-0007 / SCR-0017 cannot add theirs without a schema change |
| `WorkingSetReason` case `attention`, and the migration that widens the CHECK to accept it | SCR-0009 clause 13 | an item badged needs-attention that is neither pinned, uploading nor conflicted has no reason to be a working-set member — and the working set is the **only** channel a decoration change reaches Finder by, so the badge is computed correctly and never seen |
| An **original**-side identifier on `conflicts` (today's columns are `local_file_id` / `remote_file_id`, and neither says which side is the original) | SCR-0017 clause 15, consumed by SCR-0009 clause 8 | needs-attention for an open conflict cannot be attributed to an item: badging the wrong side puts the warning on the conflict copy, and the store cannot tell the two apart |

**Shipped 2026-08-15 with SCR-0005.** Every row above except `export_formats`, the shortcut-resolution
cache and the `transfers` reshape is now in the head schema. The column names carry this schema's
snake_case and `is_`/`has_` conventions rather than Drive's spelling, so the mapping is:
`resourceKey` → `resource_key`, `webViewLink` → `web_view_link`, `thumbnailLink` →
`thumbnail_link`, `thumbnailVersion` → `thumbnail_version`, `hasThumbnail` → `has_thumbnail`,
`shared` → `is_shared`, `ownedByMe` → `is_owned_by_me`. Two additions the table did not name were
needed for the same reason and are in with them: `metadata_version` on `items` (the other half of
`NSFileProviderItemVersion`, stored because its inputs — the full `parents` list and the Drive
capability subset — are not otherwise on the row, so recomputing it at emit time would disagree
with the value the delta wrote), and `next_attempt_at` on `errors` (SCR-0005 clause 24's
"resuming in …" figure). `Tests/AppCoreTests/Enumeration/DriveFieldContractTests.swift` fails if a
field leaves the request mask, and `Tests/SyncStoreTests/EnumerationSchemaTests.swift` fails if a
column leaves the row.

SCR-0005 also added four tables the original list did not have — `sync_settings` (clause 22's poll
interval), `sync_status` (the anchor generation, the first-sync counts, the page size used),
`change_journal` (what `enumerateChanges` answers "since anchor G" from — `items` cannot, because a
permanently deleted file leaves no row) and `page_cursors` (clause 8's spill for a page that would
exceed 500 bytes).

**Shipped 2026-08-15 with SCR-0013 — schema v2, `counters`.** One row per `(domain_id, key)` with a
signed integer `value` and an `updated_at`, domain-scoped and tombstone-guarded like every other
sync-state table, written only through `ExtensionStoring.incrementCounter(domainId:key:by:)`. It
exists because `errors` answers *what state a domain is in* and nothing answered *how many times
something happened*: SCR-0013 R21 needs a query count and a quota-units total, and R25 needs a
distinct truncation count, none of which is a condition to surface. **`key` is a closed vocabulary
declared in code (`CounterKey`), never caller text** — that is what makes SCR-0013 R21's "the query
string is never logged" a property of the schema rather than a promise about call sites, and it is
why there is no `setCounter`. This is the schema's **first forward migration**, so it is also the
first real exercise of the v1→v2 path `MigrationTests` was written for.

The same change added one write member to `ExtensionStoring`:
`insertItemsIfAbsent(_:)`, an `INSERT … ON CONFLICT DO NOTHING` over `items` with no journal entry
and no working-set change. SCR-0013 R16 is the only caller. It is a store member rather than a
call-site sequence because "insert if absent" implemented as a read plus a write is not
insert-if-absent under two processes, and this store has two by design.
| `domain_tombstones` | clause 4a | `purgeDomain` races a dying extension writer and the rows come back |
| `export_formats`, account-scoped | SCR-0011 clause 16 | the `about.get` format set has nowhere to live |
| A shortcut-resolution cache keyed `(domain_id, shortcutFileId)` | SCR-0011 clause 22 | every shortcut resolution repeats a `files.get` |
| `transfers`: `item_identifier`, `operation`, `clone_path`, `total_bytes`, `confirmed_offset`, `idempotency_key`; states `pending`/`inFlight`/`failed`/`completed`/`cancelled` **as shipped in `TransferState`** — the presentation words `queued`/`active`/`complete` are SCR-0008's `TransferRowMapping`, not this enum — **shipped 2026-08-15 as schema v2 with SCR-0007** | SCR-0007 clause 21a | a `createItem` has no `fileId` until it returns, so the unique index cannot stop a duplicate in-flight create; and R9 cannot resume a kill without the clone path |
| `domainIdentifier` on the account record | SCR-0004 clause 2 | the domain UUID has nowhere to live and AC1 has nothing to assert against |
| Per-item state on `pin_membership`: a state from the closed set `pendingEnumeration` / `pendingDownload` / `requested` / `materialized` / `skippedWorkspaceDoc` / `failed`, the item's known byte size, and a last-transition timestamp | SCR-0019 R11 | the fill has no durable representation, so a kill restarts it; and there is no way to resume from "the non-terminal rows" without a second queue table that can disagree with this one |
| A **last-access timestamp** on `items` | SCR-0016 clause 16 | the schema carries `is_materialized` and `local_bytes` and **no time column at all**, so LRU eviction has nothing to sort on and "free up the least recently used" is unimplementable |
| An `eviction_runs` table (targets, bytes considered, bytes freed, items evicted, blockers) | SCR-0016 clauses 3, 20 | a run's result and its diagnostics record have nowhere to live, and the report cannot be re-read after the sheet closes |
| `CommandName` cases `freeUpSpace`, `pinRoot`, `unpinRoot`, and the conflict resolutions `keepMine` / `keepTheirs` | SCR-0016, SCR-0019 R2, SCR-0017 | the enum is closed, and the host cannot ask the extension to do any of these — `HostStore` has no sync-state write, so a host-side resolution is not merely inconvenient but impossible |
| `enqueue(_:)` on **`ExtensionStoring`** (protocol surface only — no schema change) | SCR-0010 R13 | Retry Failed Items is invoked in the *extension's* process, and `ExtensionStoring` exposed only `acknowledgeCommand`, so the handler could not reach the queue SCR-0007 executes. The fallback — a retry implemented inside the menu handler — is a second retry path that drifts from the first. `writeCommandQueue` is already un-role-gated ("the one table both roles touch"), so this widens a protocol, not R4's sync-state rule |

**The FileProviderUI extension is a host-role store client** (SCR-0019 clause 3, applied by
SCR-0010). R4's split names host-role versus extension-role and was written when the host app was
the only host-role process; the third bundle SCR-0010 adds is a view service, not the sync engine.
It reads a selection and enqueues intent, and taking an extension-role handle there would put a
second sync-state writer in front of a store that deliberately has one. No code change here — the
clarification is that `HostStore` has more than one legitimate opener.
| `enqueue(_:)` on **`ExtensionStoring`** (protocol surface only — no schema change) | SCR-0010 R13 | Retry Failed Items is invoked in the *extension's* process, and `ExtensionStoring` exposed only `acknowledgeCommand`, so the handler could not reach the queue SCR-0007 executes. The fallback — a retry implemented inside the menu handler — is a second retry path that drifts from the first. `writeCommandQueue` is already un-role-gated ("the one table both roles touch"), so this widens a protocol, not R4's sync-state rule |

The four rows above arrived from wave-4 planning rather than from review, and three of them are
**absences rather than mistakes** — a column nobody wrote, an enum case nobody added. That is the
same failure the table above exists for, one layer later: SCR-0016's LRU reads perfectly sensibly
and cannot be built, because `items` has no time column and nothing in its own spec says so.

Every Drive field above is already in `files.list`'s default field set or costs nothing extra to
request, so **the only reason any of them was missing is that nobody wrote it down**. The field-mask
half is consolidated in `docs/plans/plan-SCR-0005.md`; this table is the storage half.

## The SQLite build is part of the contract

**This machine's system SQLite sits inside the WAL-reset data-race window, and this architecture is
the documented trigger.** Official WAL documentation §11 records a race present from 3.7.0 through
3.51.2, fixed in 3.51.3 (2026-03-13) with backports to 3.44.6 and 3.50.7. Its trigger is "two or more
database connections open on the same file, in separate threads or processes, [attempting] to write
or checkpoint at the same instant" — which is precisely host + N extension writers +
`wal_autocheckpoint`.

Measured here on 2026-08-15: `/usr/bin/sqlite3 --version` reports **3.51.0** (`…dcaapl`). GRDB on
Apple platforms links the system `libsqlite3` unless a custom SQLite is linked in. Apple may have
backported the March 2026 fix into its `aapl` fork without moving the public version number — that is
plausible and it is **not** something to assume.

Two consequences, both binding:

- The spike verdict in `docs/spikes/SCR-0001-wal-spike.md` records the running `sqlite_version()` and
  states whether the linked binary contains the WAL-reset fix. **A spike that passes on an unpatched
  3.51.0 is not a verdict** — it is a run that happened not to lose the race.
- If the system library cannot be shown to carry the fix, pin a SQLite ≥ 3.51.3 (or 3.50.7 / 3.44.6)
  rather than shipping onto an unknown one. Which of those two applies is a measurement, not a
  preference, and it is cheap to take.

## Acceptance criteria

**Two harnesses, and the difference is load-bearing.** Criteria marked **[SPM]** run under
`swift test` against the shared package (`docs/TESTING.md`) and prove schema, queue and API
behaviour. Criteria marked **[ENTITLED]** require signed, sandboxed bundles carrying
`com.apple.security.application-groups` and a real App Group container, because the mechanic under
test is sandbox-mediated (`claude-local.md` §1.3) and an unsandboxed helper in a temp directory
would pass them while proving nothing. An **[ENTITLED]** criterion asserted from an SPM helper is a
failed criterion, not a passed one.

**Reference machine.** "The dev machine" in AC5 and AC8 means the machine named in the R1 spike
verdict, recorded there by model, chip, RAM and macOS build. Timing criteria are the **median of 5
runs after one discarded warm-up run**, on a store built by the test, with no other fleet or build
running. Re-measure and re-record when the reference machine changes; these are product-set
targets, not platform guarantees.

- **AC1** [SPM] A migration run against an empty database produces the head schema, and the recorded
  schema version equals the head version.
- **AC2** [SPM] The migration-fixture mechanism exists and is proven: a fixture database is captured
  at each schema version, and migrating each captured fixture to head succeeds and preserves its
  rows. *At this feature's completion there are zero released versions, so the "each released
  version" half is vacuously satisfied;* what must actually pass now is a synthetic two-version
  case — capture a fixture at v1, add a v2 migration, migrate the fixture forward, assert rows
  preserved — plus a test that fails the build if a released version has no captured fixture.
- **AC3** [SPM] A test populates the transfer queue, claims a row, writes byte progress, then kills
  the writing process with `SIGKILL` at a **deterministic point** — after the lease claim and
  progress write have committed and before any terminal-state write — using a test-configured lease
  timeout of at most 2 s and a test-injectable clock. On restart, every non-terminal row is
  claimable again once the lease has expired, and inserting a second in-flight row for the same
  `(fileId, direction, requested_version)` is rejected by the partial unique index.
- **AC4** [ENTITLED] Three entitled processes — one host-role, two extension-role on distinct
  domains — run concurrently against one database for **60 s at a sustained ≥200 write
  transactions/sec aggregate**, with each extension-role process also reading. The run completes
  with: every operation returning within 10× the configured `busy_timeout` (this is the operational
  definition of "no deadlock" — absence of deadlock is not directly observable); zero `SQLITE_BUSY`
  errors surfacing past the retry policy to a caller; row counts matching what was written; and
  `PRAGMA integrity_check` returning `ok` afterwards. The same scenario re-run with the host-role
  process `SIGKILL`ed at 30 s also ends with `integrity_check` returning `ok`.
- **AC5** [SPM] Under 10,000 sequential single-row write transactions, the `-wal` file size is
  sampled after every 100 transactions and **no sample exceeds 16 MB**; after the last write, the
  quiescence checkpoint (R15) fires and the file is at or below 4 MB within 5 s. Peak sampled size
  is recorded in the test output so a regression is visible as a number, not only as a pass.
  (Product-set bounds — no platform guarantee exists, per `openai-gpt56.md` §1.13.)
- **AC6** [SPM] Two checks, both runnable without SCR-0002. (a) A distinctive sentinel string is
  written through every public write API of the store (as an item name, a command payload, an error
  message and a session URI), the database is checkpointed and closed, and a byte scan of the file,
  its `-wal` and its `-shm` finds the sentinel **only** in the columns it was written to — proving
  the scan itself detects what it is looking for. (b) No column, table or index name in the head
  schema matches a stated denylist (`token`, `secret`, `refresh`, `credential`, `password`,
  `client_id`, `code_verifier`), and no column is declared to hold credential material. *The
  end-to-end variant — authenticate for real and scan for the live refresh token — is a
  cross-feature check that belongs to SCR-0002's acceptance, not this one, because OAuth is out of
  scope here.*
- **AC7** [SPM] One query returns every pin root with its item count and summed resident bytes.
- **AC8** [SPM] With 100,000 item rows loaded on the reference machine, a 1,000-row enumeration page
  returns in under 50 ms (median of 5 runs, warm-up discarded), and resident memory attributable to
  the store — measured as the delta between the harness's peak RSS with the store loaded and its
  peak RSS on an empty run, so XCTest's own footprint is excluded — stays under 100 MB.
  (Product-set targets.)
- **AC9** [SPM] The host-role handle is a distinct type whose API surface contains no write member
  for items, anchors, transfers, pins, conflicts or errors — asserted two ways, because Swift has no
  built-in negative-compilation test: a test enumerates the host-role protocol's requirements and
  asserts the set contains no member on a stated write-member list, and a committed fixture source
  file exercising a host-role write is built by a script that **expects a compile failure** and
  fails the check if it compiles. A positive test asserts the host role can enqueue a command and
  that a sync-state mutation attempted through the shared coordinator with a host role is rejected
  at runtime.
- **AC10** [SPM] Error rows round-trip a non-fault class for rate limiting, automatic eviction and
  offline, and a fault class for at least one genuine failure, and repeated occurrences of one
  condition produce a single row with an incremented count and a moved last-seen time.
- **AC11** **Review gate, not a test.** `docs/spikes/SCR-0001-wal-spike.md` exists, states a verdict
  of `shared-WAL` or `fallback-XPC`, and records the macOS build, hardware, the AC4 measurements and
  the date behind it. A reviewer confirms the shipped implementation is the branch the verdict
  chose. This is the one criterion here that a machine cannot settle, and it is labelled so rather
  than dressed as an assertion.
- **AC12** [SPM] The store's own read and write APIs round-trip a Workspace-doc row whose
  `md5_checksum` and `sha256_checksum` are null without raising, and a schema test asserts both
  columns are nullable and carry no `NOT NULL` or `CHECK` constraint that would reject null. The
  store additionally exposes no API that returns "checksum mismatch" for a null input.
  *Consumers of checksums live in the transfer and conflict engines, which are out of scope; the
  obligation that they not read null as corruption (R6) is carried forward to SCR-0005 and the
  conflict feature and cannot be discharged here.*

## Out of scope

- The File Provider extension target itself, domain registration, and the Finder-facing behaviour
  (SCR-0004, SCR-0005). This feature ships the store and its access layer only.
- OAuth, the Keychain access group, and token storage (SCR-0002) — this spec only forbids
  credentials landing here.
- The recursive pin/offline mechanism and how materialization is driven (**SCR-0019**; SCR-0015 only measures which arm it should use); this spec
  provides the durable pin set the mechanism reads and writes.
- The menu-bar UI that renders this state (SCR-0008) and the error surfaces (SCR-0018).
- Encryption at rest for the database. The store holds file metadata and no credentials; FileVault
  is the disk-level control. Noted rather than assumed: `openai-gpt56.md` §1.2's ownership table
  lists "optional database key material" under Keychain, so an encrypted store was contemplated by
  the source this spec otherwise follows. Deferring it is a deliberate call, not an oversight, and
  it is revisited if a shipped requirement or a customer commitment demands it.
- Drive API client code, retry policy and rate-limit accounting; this spec stores their state.

## Assumptions

1. **GRDB.swift is the SQLite layer**, per `openai-gpt56.md` §1.2 and `gemini.md` §1. Requirements
   are stated in SQLite terms so a raw `sqlite3` implementation would satisfy them equally; nothing
   above depends on a GRDB-specific feature.
2. The store lives in the shared Swift package under `apps/macos/Sources/` (SPM `AppCore` or a new
   sibling target), so `swift test` runs the **[SPM]** criteria without Xcode signing, per
   `docs/TESTING.md`. The **[ENTITLED]** criteria cannot run there and need a separate signed
   fixture; see Assumption 4.
3. One database file for all domains, with a domain column where a row is domain-scoped. Multiple
   accounts are one file, not one file each. This is the choice that makes the concurrent-writer set
   N + 1 rather than 2 (Context & evidence), and it is the reason R1 and AC4 use three processes.
   The alternative — one file per domain, which reduces every cross-domain write conflict to zero —
   is rejected here only because R17's single-query pin occupancy and the host's single status read
   would then have to fan out across files; if the R1 spike finds shared WAL marginal rather than
   safe, revisiting this is cheaper than adopting R20.
4. **The concurrency and kill criteria need an entitled fixture, not an SPM helper.** The extension
   target does not exist yet (SCR-0004), so AC4 and the R1 spike run against a purpose-built set of
   signed, sandboxed fixture bundles — one host-shaped and two extension-shaped, matching R1's
   three-process topology — sharing an App Group and driven by a script. Spawning a plain executable from the SPM test target would exercise
   ordinary filesystem SQLite and answer none of the question the spike exists for, so it is not an
   acceptable substitute. The fixture is re-pointed at the real extension when SCR-0004 lands, and
   until then the entitled criteria run on demand rather than in `swift test`.
5. The brief's second open question — single-writer versus a transaction coordinator — is settled
   here as **both**: single logical writer plus one coordinator in shared code, per
   `openai-gpt56.md` §1.2. It is recorded as an assumption rather than a finding because that
   guidance is Medium Confidence and explicitly an inference.
6. Lease timeout, `wal_autocheckpoint` threshold, `busy_timeout` and retry backoff are chosen during
   the spike from its measurements rather than pre-set here.

## Decisions (formerly open questions)

Settled 2026-08-15 by out-of-family review (`docs/reviews/review-SCR-0001.md`). None was waiting on
a human; three were waiting on a first-party read that nobody had done.

- **Does shared WAL across an App Group work between a File Provider extension and the host?**
  **Shared WAL is the build target, and R20 (per-process store + XPC) is the fallback, not a coequal
  architecture.** The mechanism is specified rather than mysterious: WAL needs a local filesystem,
  same-host processes, and a writable directory for `-shm`; an App Group container is that directory,
  and Apple documents that group-entitled processes may read and write it and may use POSIX shared
  memory and locks. The corpus disagreement was misread — `claude-local.md`'s
  `INSUFFICIENT_EVIDENCE` is about the *File Provider pairing*, not about WAL itself, and `gemini.md`'s
  "industry standard" overclaims. **R1 remains the go/no-go measurement**, on entitled fixtures and
  then on the real extension now that SCR-0004 has landed one. Stop treating this as a design fork.
- **Is the ~24.86 KB/s background write throttle real?** **Do not design to it, and do not put that
  number or anything derived from it in R3, R15, AC4 or AC5.** It has no Evidence Table row and its
  citation is an unattributed search redirect; `gemini.md` scopes it to *background inactive
  applications*, which a File Provider extension serving a Finder request is not — `fileproviderd` is
  a launchd daemon and the extension is loaded to do work. App Nap I/O throttling is real for idle
  apps. Applying this figure would make AC4's 200 tx/s and a 100k-item first sync impossible by
  construction, which is a reason to doubt the number rather than to shrink the product. If a
  write-rate ceiling exists, R1/AC4 on a real extension is where it appears.
- **Does a stored Drive `startPageToken` ever expire?** **No — first-party, current.** Both
  `changes.list` and `getStartPageToken` state "The page token doesn't expire" (retrieved
  2026-08-15). The `perplexity.md` claim `SYNTHESIS.md` flagged as undocumented is, as of this
  reading, documented. Keep R7's validity flag for **invalidation**, not for a TTL we invent: do not
  refresh on age, and do not full-re-enumerate because a token is old. A token can still be
  *rejected*, which is SCR-0005 clause 17's discriminator.
- **What write volume does a 100k-item initial enumeration generate?** **Bounded from Drive's page
  size and R15; it does not need SCR-0005 to answer.** `files.list` caps `pageSize` at 1,000, so
  ~100 pages; the payload is tens of MB of *database*, not of WAL, provided checkpoints complete.
  Batched pages are ~100 commits, not 100k. **The hazard is not row count — it is an overlapping
  reader during first sync**, because continuous writes mean the quiescence checkpoint never fires
  and only `wal_autocheckpoint` runs; a working-set enumerator, the host popover, or the other
  domain holding a snapshot is what lets the WAL grow. That is AC5's reader arm, and this question
  closes into it.

## Risks

- **The spike returns "unsafe" and the fallback costs more than budgeted.** An XPC control plane
  (R20) is a larger surface than a shared file, and every reader becomes an IPC client. Mitigated by
  holding the access-layer API fixed so only the implementation moves — but the schedule risk is
  real, and this is why R1 runs first.
- **Silent corruption under a rare interleaving.** Several sandboxed processes over a group
  container is exactly the case with no first-party benchmark, and the count grows with the number
  of signed-in accounts. AC4 plus `PRAGMA integrity_check` is a tripwire, not a proof; a corrupt
  store is indistinguishable from a sync bug at the UI, so a rebuild-from-remote path (SCR-0014) is
  the real backstop.
- **The harness proves the wrong thing.** The single most likely way this feature ships broken is an
  entitled criterion quietly satisfied by an unsandboxed SPM helper: green suite, unanswered
  question, and the failure surfaces later as field-only corruption. The [SPM]/[ENTITLED] split and
  the explicit rule in Assumption 4 exist for that, and a reviewer should check *how* AC4 ran before
  believing that it passed.
- **`synchronous=NORMAL` promises less than "durable queue" sounds like.** R3 survives process
  termination, which is what AC3 asserts, but a kernel panic or power cut can lose the last commits
  — a claimed transfer, a fresh page token, a just-enqueued command. Recovery is re-derivation from
  Drive, so anything whose loss would be unrecoverable must not live only in this store.
- **WAL growth kills the extension in the field but not in the test.** The reported failure mode
  involves sustained load over long periods; a 10,000-transaction test may not reproduce it. Peak
  `-wal` size is worth carrying as a telemetry field rather than only a test assertion.
- **The extension's memory ceiling is unknown**, so a schema decision that looks cheap can be the
  thing that gets the process killed with an unattributable crash (`SYNTHESIS.md`). R19's bounded
  reads are the mitigation; violating them anywhere reintroduces the risk everywhere.
- **The local-state columns drift from what macOS believes.** `is_materialized` and `local_bytes`
  are a cache of something the system owns, and eviction can happen without us. Any UI reading them
  as truth will eventually lie about disk usage; they must be reconciled, not trusted.
- **Single-writer discipline is only enforced by our own API.** Nothing at the SQLite level stops a
  future host-side code path from opening a write handle, and nothing stops two extension instances
  from writing the same domain-scoped row if a domain column is ever forgotten. AC9 catches the
  host case at the type level today; the cross-domain case is caught only by review.

## Review record

- **2026-08-15 — adversarial review, in-family (logged downgrade).** The out-of-family lane
  (codex `gpt-5.6-sol`) is rate-limited until 2026-08-20, so this spec was refuted by the same model
  family that wrote it. Findings applied: the per-domain extension-instance count, the R2/R20
  contradiction, the mis-citation on R6, the overstated provenance of the ~24.86 KB/sec throttle,
  the SPM-helper harness that could not prove AC4, AC6's dependency on out-of-scope OAuth, and the
  unparameterised timing and negative-compilation criteria. Re-run out-of-family after 2026-08-20
  before treating the spike design as settled.

## Progress

**2026-08-15 — implemented, [SPM] lane green, AC4/AC11 open.**
Gate: `cd apps/macos && swift build && swift test` — 50 tests, 3 skipped, 0 failures.

Delivered: `apps/macos/Sources/SyncStore` (schema, migrations, both role handles, transfer queue
with leases, pin occupancy, error classes, WAL bound, change notification) plus
`Sources/SyncStoreSpikeHelper` and `Tests/SyncStoreTests`.

Acceptance:

| AC | Lane | State |
|---|---|---|
| AC1, AC2, AC3, AC5, AC6, AC7, AC8, AC9, AC10, AC12 | [SPM] | passing in `swift test` |
| AC4 | [ENTITLED] | **open** — tests committed and skipped, each naming why |
| AC11 | review gate | **open** — verdict not recorded; see below |

**AC4 and AC11 are parked, not passed.** Both require signed, sandboxed bundles carrying
`com.apple.security.application-groups` against a real App Group container. Building them needs a
Developer Team ID, which this repository never commits, and the extension target does not exist until
SCR-0004. `docs/spikes/SCR-0001-wal-spike.md` records the unentitled measurements, states the verdict
as OPEN, and lists the four steps that would close it. The implementation ships on the shared-WAL
branch (R2–R19) **unverified at the sandbox boundary** — a recorded position, not an oversight.

Two defects the three-process spike run found and the fix for each are in the spike doc: a racing
open dying on `PRAGMA journal_mode = WAL` (which bypasses `busy_timeout`), and concurrent migrations
racing because `DatabaseMigrator` reads the applied set outside the transaction that writes it. Both
are now guarded by a test in the default gate.
