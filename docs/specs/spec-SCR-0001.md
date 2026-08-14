# spec-SCR-0001 — The durable store both processes share

**Status:** Triaged · **Surface:** macos · **Pipeline:** native / logic-only · **Priority:** P0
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
  commands such as `pauseDomain` / `pinRoot` / `unpinRoot` / `retryTransfer` — is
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
  across two sandboxed processes needs the `-shm` file and **write access to the directory, not
  just the file**. `SYNTHESIS.md` lists this as disagreement 3 and says "resolve empirically".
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
    state, and the extension's acknowledgement. `pauseDomain`, `pinRoot`, `unpinRoot` and
    `retryTransfer` are representable (`openai-gpt56.md` §1.2). Commands are records of intent, not
    RPC — a command enqueued while the extension is not running is executed when it next runs.
    *Scope note:* the brief's "What" does not enumerate a command queue. It is added deliberately
    because the brief's second open question makes the host's write surface part of the ownership
    rule, and the `openai-gpt56.md` §1.2 ownership table places the command queue in shared SQLite.
    This spec owns the table, its schema and its enqueue/ack transitions; **it does not own the
    semantics of any command**, which belong to the features that execute them (SCR-0008, SCR-0015).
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

## Acceptance criteria

- **AC1** A migration run against an empty database produces the head schema, and the recorded
  schema version equals the head version.
- **AC2** For every released schema version there is a fixture database at that version; migrating
  each one to head succeeds and preserves its rows.
- **AC3** A test that populates the transfer queue, kills the writing process with `SIGKILL`
  mid-transfer, and restarts it, finds every non-terminal row claimable again after the lease
  timeout, and the duplicate-guard index rejects a second in-flight row for the same
  `(fileId, direction, requested_version)`.
- **AC4** Two OS processes writing concurrently to the same database for a fixed duration complete
  with zero corruption, zero `SQLITE_BUSY` escapes past the retry policy, and no deadlock; the
  database passes `PRAGMA integrity_check` afterwards.
- **AC5** Under 10,000 sequential single-row write transactions the `-wal` file never exceeds 16 MB,
  and within 5 seconds of the last write it is at or below 4 MB. (Product-set bounds — no platform
  guarantee exists, per `openai-gpt56.md` §1.13.)
- **AC6** After a full round trip that authenticates and syncs against a stub, a byte scan of the
  database file, its `-wal` and its `-shm` finds no occurrence of the test refresh-token sentinel,
  and no column in the head schema is named for a token or secret.
- **AC7** One query returns every pin root with its item count and summed resident bytes.
- **AC8** With 100,000 item rows loaded, a 1,000-row enumeration page returns in under 50 ms and
  peak RSS of the test process stays under 100 MB on the dev machine. (Product-set targets.)
- **AC9** A host-role handle exposes no compiling call site that writes items, anchors, transfers,
  pins, conflicts or errors; a test asserts the host role can enqueue a command and cannot mutate
  sync state.
- **AC10** Error rows round-trip a non-fault class for rate limiting, automatic eviction and
  offline, and a fault class for at least one genuine failure, and repeated occurrences of one
  condition produce a single row with an incremented count.
- **AC11** The spike verdict from R1 exists as a written record with the measured evidence behind
  it, and the implementation matches whichever branch it chose.
- **AC12** Every checksum-consuming path is exercised with a Workspace-doc row whose checksum
  columns are null, and does not report corruption or a mismatch.

## Out of scope

- The File Provider extension target itself, domain registration, and the Finder-facing behaviour
  (SCR-0004, SCR-0005). This feature ships the store and its access layer only.
- OAuth, the Keychain access group, and token storage (SCR-0002) — this spec only forbids
  credentials landing here.
- The recursive pin/offline mechanism and how materialization is driven (SCR-0015); this spec
  provides the durable pin set the mechanism reads and writes.
- The menu-bar UI that renders this state (SCR-0008) and the error surfaces (SCR-0018).
- Encryption at rest for the database. The store holds file metadata and no credentials; FileVault
  is the disk-level control. Revisit only if a shipped requirement demands it.
- Drive API client code, retry policy and rate-limit accounting; this spec stores their state.

## Assumptions

1. **GRDB.swift is the SQLite layer**, per `openai-gpt56.md` §1.2 and `gemini.md` §1. Requirements
   are stated in SQLite terms so a raw `sqlite3` implementation would satisfy them equally; nothing
   above depends on a GRDB-specific feature.
2. The store lives in the shared Swift package under `apps/macos/Sources/` (SPM `AppCore` or a new
   sibling target), so `swift test` runs it without Xcode signing, per `docs/TESTING.md`.
3. One database file for all domains, with a domain column where a row is domain-scoped. Multiple
   accounts are one file, not one file each.
4. The two-process concurrency and kill tests are driven from the SPM test target spawning a helper
   executable, because the extension target does not exist yet. The tests are re-pointed at the real
   extension when SCR-0004 lands.
5. The brief's second open question — single-writer versus a transaction coordinator — is settled
   here as **both**: single logical writer plus one coordinator in shared code, per
   `openai-gpt56.md` §1.2. It is recorded as an assumption rather than a finding because that
   guidance is Medium Confidence and explicitly an inference.
6. Lease timeout, `wal_autocheckpoint` threshold, `busy_timeout` and retry backoff are chosen during
   the spike from its measurements rather than pre-set here.

## Open questions

- Does SQLite WAL across an App Group container work reliably between a File Provider extension
  and its host on macOS? Unresolved in the literature (`claude-local.md` §1.3 INSUFFICIENT_EVIDENCE
  against `gemini.md` §1); R1 settles it empirically, and R20 is the fallback.
- Is the ~24.86 KB/sec sustained background write throttle real on our target macOS versions, and
  does it apply to a `fileproviderd`-hosted extension? The claim is community-forum sourced
  (`gemini.md` §1 / Evidence Table) and unverified against Apple.
- Does a stored Drive `startPageToken` ever expire? `SYNTHESIS.md` lists this as unknown and flags
  `perplexity.md`'s "does not expire" as undocumented. The validity flag in R7 exists so the answer
  can change without a migration.
- What write volume does a real 100k-item domain actually generate during initial enumeration? This
  decides whether the WAL bounds in AC5 are comfortable or tight; measurable only once SCR-0005 runs.

## Risks

- **The spike returns "unsafe" and the fallback costs more than budgeted.** An XPC control plane
  (R20) is a larger surface than a shared file, and every reader becomes an IPC client. Mitigated by
  holding the access-layer API fixed so only the implementation moves — but the schedule risk is
  real, and this is why R1 runs first.
- **Silent corruption under a rare interleaving.** Two sandboxed processes over a group container is
  exactly the case with no first-party benchmark. AC4 plus `PRAGMA integrity_check` is a tripwire,
  not a proof; a corrupt store is indistinguishable from a sync bug at the UI, so a
  rebuild-from-remote path (SCR-0014) is the real backstop.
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
  future host-side code path from opening a write handle. AC9 catches it at the type level today;
  it needs to stay a review rule.
