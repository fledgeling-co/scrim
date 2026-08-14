# Out-of-family spec review — SCR-0001

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** every spec in this repo was drafted and then reviewed by the
same model family, so shared blind spots are unexcluded. This spec's own Review
record already logs that the only prior adversarial pass was in-family, and
asks for an out-of-family re-run before the spike design is treated as settled.
Codex (`gpt-5.6-sol`) is rate-limited until 2026-08-20. This lane is not Codex
but it is outside Claude's family, which is the property that pass was buying.
Recorded as a substitution, not as the original gate.
**Date:** 2026-08-15
**Scope:** `docs/specs/spec-SCR-0001.md` in full, plus `spec-SCR-0002.md`,
`spec-SCR-0004.md` (including the `purgeDomain(_:)` amendment),
`spec-SCR-0005.md`, `spec-SCR-0007.md`, `spec-SCR-0008.md`,
`spec-SCR-0016.md`, and the official texts the spec paraphrases:
SQLite WAL (`https://www.sqlite.org/wal.html`, last updated 2026-04-13),
`PRAGMA synchronous`, Drive `changes.list` / `getStartPageToken`,
Apple App Groups / File Provider process lifetime. This item is being
implemented now; findings are ordered by what would be baked into the
schema or the concurrency model.

---

## Job 1 — Refute

### WAL / App Group / sandbox claims that are correct

These were re-read from SQLite and Apple, not from the spec's paraphrase.

- **`journal_mode=WAL` across processes on one host.** Official: readers do
  not block writers and a writer does not block readers; "there can only be
  one writer at a time"; all processes must be on the same machine because
  the wal-index is shared memory. An App Group container is a local APFS
  directory, not a network filesystem. The spec's "N extension-role writers
  serialize via `BEGIN IMMEDIATE`" is the right reading. Gemini's table
  ("without locking the main DB file") is the sloppy paraphrase; this spec
  did not copy it.
- **`-shm` needs write access to the directory.** Official §1 / §5 / §7: the
  opener must have write privilege on the `-shm` if it exists, "or else write
  access on the directory containing the database file if the `-shm` file
  does not exist"; the wal-index is an ordinary file mmapped in the same
  directory as the database. `claude-local.md` §1.3 and R2/R1 are right, and
  the [ENTITLED] split is load-bearing for that reason.
- **`synchronous=NORMAL` in WAL.** Official: writers omit the per-commit
  sync; a power loss or hard reboot can lose the last commits; the database
  will not corrupt. An application crash (including `SIGKILL`) is not that
  case. R3 and the Risks paragraph that walks this back are correct. AC3
  (kill *after* the claim/progress commit) is the right assertion.
- **`BEGIN IMMEDIATE`.** Takes the reserved lock at `BEGIN`, which is what
  stops two `DEFERRED` writers deadlocking on the upgrade to reserved. Right
  for N writers on one file.
- **`wal_autocheckpoint` default.** 1000 pages ≈ 4 MB. AC5's 16 MB peak is
  comfortable for a *single sequential writer*. That is not the same as the
  named field failure (see finding 4).
- **App Group as the share.** Apple: a process with
  `com.apple.security.application-groups` can
  `containerURL(forSecurityApplicationGroupIdentifier:)` and read/write that
  directory; the group also enables POSIX shared memory / locks. Two
  sandboxed, group-entitled processes opening one WAL file in that directory
  is the documented mechanism. The remaining empirical question is
  `fileproviderd`'s sandbox profile, not WAL-over-App-Group in the abstract.
- **One extension process per domain.** Confirmed by the replicated
  initializer contract and by the `invalidate()` lifetime: the system
  creates an instance per domain and calls `invalidate()` just before
  deallocating that process (domain removed, idle, or shutdown). Context &
  evidence's N-writer framing is right.
- **Drive checksums (R6).** Docs Editors files have no `md5Checksum`,
  `sha256Checksum`, or `headRevisionId`. AC12 is the right store-side gate.
- **Notification is a hint (R18).** Darwin notifications are coalesced and
  droppable. SCR-0008 already consumes the store on notification *and* on
  popover presentation. Correct.
- **No credentials in this file (R16 / AC6).** The split with SCR-0002's
  Keychain is right. AC6's "scanner works" positive control plus a name
  denylist is the most this spec can assert; the live-token scan belongs to
  SCR-0002.
- **`[SPM]` / `[ENTITLED]` split and Assumption 4.** The most likely way
  this ships broken is an entitled criterion satisfied by an unsandboxed
  helper. Named, and the right shape.

### Findings

**1. R5 / R8 / R12 / R13 — identity is `fileId` (or nothing), not
`(domain, …)`. This will be baked into the schema tomorrow.**

R5: "Keyed by the Drive `fileId` as the stable identity — never a path."

R8: "A partial unique index on `(fileId, direction, requested_version)` over
non-terminal rows makes a duplicate in-flight transfer impossible to insert."

R12: "Rows carry the affected `fileId` where one applies … so a repeating
condition is one row."

R13: command name, JSON payload, enqueued time, state, ack — no domain.

Assumption 3 says "a domain column where a row is domain-scoped" and the
Risks section already names the failure: "nothing stops two extension
instances from writing the same domain-scoped row if a domain column is
ever forgotten." The requirements then forget it.

Drive `fileId` is unique per *resource*, not per *account*. SCR-0004 AC2 is
two accounts mounted at once. SCR-0005 clause 2 enumerates Shared Drives
under each account's root. Two signed-in accounts that are both members of
the same Shared Drive see the same `fileId`. A PK or unique index on
`fileId` alone makes the second account's insert a collision or a silent
overwrite. Item identifiers in SCR-0005 are already
`gdrive:<domainUUID>:<driveId-or-myDrive>:<googleFileId>` — the store key
must be at least `(domain, fileId)`.

R13 is worse in a different way: with one extension instance per domain, a
command that does not name a domain is unroutable. `pinRoot` / `retryTransfer`
cannot be executed by "the" extension.

**Correction.** Every domain-scoped table's primary key (or unique identity)
starts with the domain identifier. Concrete:

- `items`: `PRIMARY KEY (domain_id, file_id)`; store `drive_id` as well
  (SCR-0005's identifier is not reconstructible without it).
- `transfers`: partial unique index
  `(domain_id, file_id, direction, requested_version)` *and* a separate
  identity for rows that do not yet have a Drive `fileId` (finding 2).
- `errors`: unique on `(domain_id, file_id, class)` (or the equivalent
  "one row per condition per domain").
- `commands`: required `domain_id`; an enqueue without one is a programmer
  error, not a valid row.
- `pins` already has "requesting account" — keep it, and key membership by
  domain as well.

AC1's "head schema" must enumerate these keys. A version-number-only
migration test will pass a `fileId`-only PK.

**2. R8 / R9 / AC3 — the transfer row cannot represent SCR-0007's queue.**

R8: "direction (upload/download), Drive `fileId`, requested content version,
byte progress, resumable-upload session URI and its expiry, attempt count,
next-attempt time, state, and a claim lease (owner id + heartbeat time)."

R9: "A row whose lease heartbeat is older than the lease timeout returns to
`pending`."

SCR-0007 R8, which this store must hold, commits *before the first byte* a
row carrying: the File Provider item identifier, the operation, the source
clone path, the total byte count, the session URI (null for media/multipart),
the confirmed byte offset (updated only from a server `Range`), and — for
`createItem` — a client-generated idempotency key. SCR-0007 R21's states are
`waiting` / `active` / `paused` / `failed` / `complete`. SCR-0007 R9 resumes
any non-terminal row on relaunch; it does not wait for a lease to expire.

Two defects, both schema-baking:

1. A Finder `createItem` has **no Drive `fileId`** until the create
   completes. R8's identity and AC3's unique index are on `fileId`. The
   primary upload path is unrepresentable. SCR-0007 AC14 asserts a `waiting`
   row is readable *before the first byte* for a 1 MB new local file.
2. `direction (upload/download)` cannot represent a metadata-only
   `files.update` or a `deleteItem` (both required to have a row, SCR-0007
   R8 / R4). "Byte progress" is not "confirmed offset from `Range`". There
   is no clone path, no idempotency key, no `waiting` state.

The lease model can sit *on top* of 0007's states (a claimed `active` row
has a heartbeat so a second instance of the same domain cannot double-drive
it). It cannot replace them, and with one instance per domain the lease is
crash-recovery, not cross-process arbitration.

**Correction.** Replace R8's column list with the union, domain-scoped:

- identity: `domain_id` + a store-assigned row id; Drive `fileId` nullable
  until the server returns one
- File Provider item identifier
- operation (`create` / `modifyContents` / `modifyMetadata` / `delete` /
  `download`), not just direction
- clone path, total bytes, confirmed offset, session URI + expiry
- idempotency key (required on `create`)
- states: `waiting` | `active` | `paused` | `failed` | `complete`
- optional claim lease on `active` for kill/relaunch

Rewrite AC3 around 0007's actual recovery: after `SIGKILL`, a non-terminal
row is resumed (or, if leased, becomes claimable once the lease expires);
a second in-flight row for the same `(domain, item, operation, content
version)` is rejected; a `create` without a `fileId` is representable.
Keep the injectable clock.

**3. R4 / AC9 close the host write set on "commands only". SCR-0002 and
SCR-0004 both need host writes to this file. `purgeDomain` as amended is
one of those writes, not the only one.**

R4: "Only extension-role handles write the sync-state tables (items,
anchors, transfers, pins, conflicts, errors); the host-role handle writes
only the command table and reaches every other table through read APIs."

AC9: "The host-role handle is a distinct type whose API surface contains no
write member for items, anchors, transfers, pins, conflicts or errors."

SCR-0004 clause 16 (applied amendment): "`purgeDomain(_:)` is a host-role
exception to SCR-0001 R4 and SCR-0001 must expose it as one."

SCR-0002 R16: "Non-secret account facts (id, email, display name,
connection state, last error class) go to the SCR-0001 shared store behind
an `AccountRecordStore` protocol." Sign-in is host-only. SCR-0004 clause 2
then says the account record is "deliberately *not* a SCR-0001 sync table"
and lists the seven sync tables as the whole of 0001. Those two sentences
together put `accounts` in this SQLite file and out of this spec. R14 / AC1
create the head schema from an empty database. If v1 has no `accounts`
table, 0002 has nowhere to put the row 0004 AC1 asserts against.

AC9 as written **fails if `purgeDomain` exists**, and **passes if the host
cannot write accounts**. Both are wrong.

**Correction.** R4 is a rule over *named sync-state tables*, not over the
file. Host-legal writes are:

- `commands` enqueue (already)
- `accounts` (owned by SCR-0002; host-writable; not a sync table; present
  in the v1 head schema so 0002 does not invent a second database)
- `purgeDomain(_:)` (finding 8)
- no other insert/update on items / anchors / transfers / pins / conflicts
  / errors

AC9's write-member denylist stays, with `purgeDomain` as the documented
exception on the host type. A second AC asserts the host can upsert an
account row and cannot insert an item row. R14's head schema lists
`accounts` as a table this file contains and this spec does not own the
semantics of.

SCR-0005 clause 20 already assigned a working-set membership table to this
spec ("adding it is SCR-0001's change"). Put it in v1, extension-writable,
reason column accepting `materialized | pinned | favorite | recent |
pending_upload | conflict`. Deferring it to a 0005 migration is how the
"seven tables" list becomes a closed enum by accident.

Later tables (EvictionRun, quota cache, pending counts, first-sync
counters, xattrs) can be migrations. The head schema is not a closed set;
R14 is the mechanism. Do not generate a Swift enum of "the" tables.

**4. R15 / AC5 measure sequential `-wal` file size in one process. Official
SQLite says that is not how a WAL grows without bound.**

R15: "The access layer keeps the `-wal` file bounded under sustained writes
via `wal_autocheckpoint` plus an explicit checkpoint on quiescence, and
long-lived write transactions are prohibited — writes are short and
committed, never held open across a File Provider callback. 'Quiescence' is
a named, testable trigger: no write has been committed through the access
layer for the configured quiescence interval."

AC5 [SPM]: "Under 10,000 sequential single-row write transactions, the
`-wal` file size is sampled after every 100 transactions and **no sample
exceeds 16 MB**; after the last write, the quiescence checkpoint (R15)
fires and the file is at or below 4 MB within 5 s."

Official WAL §6, three named ways the file grows without bound:

1. automatic checkpoint disabled
2. **checkpoint starvation** — "if a database has many concurrent
   overlapping readers and there is always at least one active reader, then
   no checkpoints will be able to complete"
3. a single very large write transaction

And, separately: "The checkpoint does not normally truncate the WAL file
(unless the `journal_size_limit` pragma is set). Instead, it merely causes
SQLite to start overwriting the WAL file from the beginning."
`SQLITE_CHECKPOINT_TRUNCATE` is the mode that shrinks the file; PASSIVE
(the autocheckpoint default) does not.

So:

- R15 bans long-lived *writes*. The official unbounded-WAL cause in this
  architecture is long-lived *reads*. File Provider `enumerateItems` /
  `enumerateChanges`, the working-set enumerator, and the host popover are
  all readers. Two domains enumerating at once plus a host status read is
  exactly "always at least one active reader."
- AC5 is `[SPM]`, one process, sequential writes. Autocheckpoint will keep
  the file near 4 MB. The test cannot fail the failure mode the spec named
  (gemini's 7 GB `-wal`). It will pass on a store that blows up the first
  time SCR-0005 runs a 100k enum with the host popover open.
- AC5's "file is at or below 4 MB" after quiescence is **unsatisfiable with
  default checkpointing**. PASSIVE/RESTART leave the high-water mark on
  disk. The access layer must set `journal_size_limit` or checkpoint with
  `TRUNCATE` (and TRUNCATE blocks readers — do not run it while an
  enumerator is mid-page).
- Quiescence defined as "no write for N seconds" is the interval during
  which readers are *most* likely still open (host painting a popover,
  Finder enumerating). A PASSIVE checkpoint then does not reset the WAL.

**Correction.** R15 becomes: writes *and reads* that the access layer
opens are short; no read or write transaction is held across a File
Provider callback or a Drive round-trip; `wal_autocheckpoint` stays;
quiescence checkpoint is `TRUNCATE` (or `journal_size_limit` is set to the
AC5 bound); a TRUNCATE that returns `SQLITE_BUSY` is retried, not ignored.
AC5 stays as a sequential regression number, and gains a second arm —
`[ENTITLED]` or at least two-process `[SPM]`: a reader holds a snapshot
across 10,000 writes, then releases; the `-wal` must still fall to the
bound within the quiescence interval after the reader ends. Without that
arm, AC5 is the harness proving the wrong thing, which is already this
spec's named risk.

**5. R13 lists `pauseDomain` as a durable command. SCR-0004 and SCR-0008
implement pause as host-side `disconnect`. The extension does not execute
it.**

R13: "`pauseDomain`, `pinRoot`, `unpinRoot` and `retryTransfer` are
representable."

SCR-0004 clause 22: pause/resume is
`disconnect(reason:options:completionHandler:)` /
`reconnect(completionHandler:)` on that account's manager, "no custom XPC
command, no app-level 'paused' flag."

SCR-0008 R9: "Pause calls `NSFileProviderManager.disconnect` … No local
'paused' flag gates transfers."

`disconnect` is a host API. It does not need the extension to be running.
Putting `pauseDomain` in a queue the extension drains is a second, unused
path that a later implementer will wire "to be safe," at which point pause
is both a framework call and a command, and the two can disagree.

`pinRoot` / `unpinRoot` / `retryTransfer` as *durable* intents remain
valid: those need the extension, and R13's "enqueued while the extension is
not running is executed when it next runs" is the reason the table exists.
SCR-0008 R11's live XPC path is the when-running half. Both can exist.
`cancel` is live-only (0008); it does not need a durable row.

**Correction.** Drop `pauseDomain` from R13. The representable commands are
`pinRoot`, `unpinRoot`, `retryTransfer` (and later additions from the
features that own their semantics). Pause/resume is not a command. Every
command row carries `domain_id` (finding 1).

**6. This machine's system SQLite is in the WAL-reset-bug window, and this
architecture is the bug's trigger.**

Official WAL §11 (updated 2026-04-13): a data race, present in 3.7.0
through 3.51.2, fixed in 3.51.3 (2026-03-13) and backports 3.44.6 / 3.50.7.
Trigger: "two or more database connections open on the same file, in
separate threads or processes, and when those two connections attempt to
write or checkpoint at the same instant." That is host + N extension
writers + `wal_autocheckpoint`.

This Mac's `/usr/bin/sqlite3` identifies as **3.51.0** (2025-06-12, `aapl`
suffix). GRDB on Apple platforms uses system `libsqlite3` unless a custom
SQLite is linked. Apple may have backported the March 2026 fix into the
`aapl` fork without bumping the public version; that is not something to
assume.

**Correction.** R3 (or Assumption 1) pins SQLite ≥ 3.51.3 (or 3.50.7 /
3.44.6). If GRDB is left on the system library, the spike verdict
(`docs/spikes/SCR-0001-wal-spike.md`) records the running
`sqlite_version()` and a statement that the binary contains the WAL-reset
fix. A spike that passes on an unpatched 3.51.0 is not a verdict.

### `purgeDomain(_:)` — not safe as SCR-0004 states it

SCR-0004 clause 16: "Purge is the one host write to those tables, it
happens only after the domain is deregistered (so no extension can be
racing it), and it is scoped by domain identifier."

The *reason* for the exception is right. After `removeDomain` there is no
extension left to delete the rows; clause 2 mints a fresh UUID on the next
sign-in; without a host purge the old 100k rows are a permanent corpse, and
an AC that only checks the account record stays green over it. Sign-out
(clause 16a) must not purge. The delete is `WHERE domain_id = ?` and is
idempotent (21c resumes a suffix).

The *safety claim* is false.

`removeDomain`'s completion means the domain is unregistered. It does not
mean the extension process has exited. Apple calls `invalidate()` "just
before terminating your extension process." In-flight
`createItem` / `modifyItem` / delta-apply callbacks can still commit after
the host's `removeDomain` returns. A `DELETE` that races a dying writer
either deadlocks on `BEGIN IMMEDIATE` until the writer commits (and then
the commit reinserts the corpse) or completes and is followed by those
inserts. "No extension can be racing it" is not a property of
`removeDomain`.

A single `DELETE FROM items WHERE domain_id = ?` over 100k rows is
official WAL §6's third growth mode ("very large write transaction"). It
contradicts R15's short-write rule and can itself produce the 7 GB `-wal`
this spec exists to prevent.

**What the exception needs, in this spec:**

1. **A durable tombstone, written first, host-legal.**
   `purgeDomain` begins by inserting `(domain_id, purged_at)` into a
   `domain_tombstones` table the coordinator consults on every sync-state
   write. A write to a tombstoned domain is rejected (same runtime path
   AC9 already requires for a host-role mutation). The tombstone outlives
   the `DELETE`, so a late insert after purge does not resurrect the
   corpse. A new sign-in mints a new UUID (0004 clause 2), so the tombstone
   does not block the next account.

2. **Then batched, domain-scoped deletes**, not one 100k-row transaction.
   Chunk size is an implementation constant; each chunk is a short
   `BEGIN IMMEDIATE`. After the last chunk, a `TRUNCATE` checkpoint.
   Restartable: `DELETE WHERE domain_id = ?` is the unit, 21c can re-enter.

3. **Sequence relative to 0004 clause 16.** Tombstone *before*
   `removeDomain` (or as the first instruction inside `purgeDomain`, and
   0004 calls it before `removeDomain` as well as after). After
   `removeDomain`, finish the deletes. The current "remove then purge"
   order leaves the whole teardown window uncovered.

4. **AC9 carve-out**, as finding 3. The host type exposes `purgeDomain`
   and no other sync-state write. The compile-fail fixture still exists
   for `insertItem`. A new AC: given rows for domains A and B, a dying
   extension-role writer still committing A's items, `purgeDomain(A)`
   ends with zero A rows *and* a tombstone that rejects a subsequent A
   insert; B is untouched.

5. **Not on sign-out. Callable from 0004 21a (orphan remove)** as well as
   clause 16, or the orphan path leaves the same corpse.

6. **R15 exception in writing, not in spirit.** Purge is the one
   operation allowed to issue many short deletes in a row; it is not
   allowed to hold one open transaction across the whole domain.

Until those six are in 0001, do not implement `purgeDomain` as "host
`DELETE FROM … WHERE domain =` after `removeDomain`." That is the
exception as currently stated, and it is the one that will be baked.

### Requirements with no covering AC (not otherwise above)

- **R7** (per-domain-per-scope anchors, validity flag). No AC. The flag is
  cheap and stays (Job 2c); add a one-row round-trip.
- **R11** (conflicts hold both sides; no "discarded" representation). No AC.
- **R13 ack transitions.** AC9 only asserts the host can enqueue.
- **R14 failure path.** "A migration that fails leaves the database at its
  prior version" is untested. AC1/AC2 only test success.
- **R18** (observation API + coalesced notification + "do not trust it").
  No AC at all. A missed-notification test is the one that makes the
  "hint, not truth" sentence real.
- **R19** "no API returns an unbounded row set." AC8 times a 1,000-row
  page; it does not assert every public read is paged.

AC2's "zero released versions" half is already labelled vacuous; the
synthetic v1→v2 case is the real gate. Leave it.

AC4's "10× `busy_timeout`" as the definition of "no deadlock" is
operational, not vacuous. SQLITE_BUSY on last-connection cleanup and on
recovery (official WAL §9) is expected; the retry policy is the right
place to absorb it. AC4 only `SIGKILL`s the *host*. R1's writer-kill
belongs in the spike, which already names it — do not pretend AC4 covers
R1.

AC11 as a review gate is honest. Keep it.

### Not defects

- R1 / R20 / AC11 as a go/no-go, with R20 holding the access-layer API
  fixed. Right shape. The literature will not resolve Q1.
- Assumption 3 (one file, all domains) given R17. Right trade; revisit
  only if the spike is *marginal*, as the spec already says.
- Assumption 5 (single logical writer + one coordinator). Right, and
  correctly labelled an inference.
- R6 / AC12 (null checksums are not corruption). Right, and correctly
  handed on to SCR-0005 / SCR-0007 / the conflict feature.
- R16 / AC6 secrecy split with SCR-0002. Right.
- R18's scope boundary (notification ships here; poll cadence is
  SCR-0008). Right.
- `synchronous=NORMAL` durability walk-back (R3, Risks). Right, and
  matches official WAL.
- Encryption-at-rest deferred, with the Keychain "optional database key
  material" line acknowledged. Right for a metadata store.
- Local-state columns as a labelled cache (R5, Risks). Right; SCR-0016
  already depends on them being reconciled, not trusted.

---

## Job 2 — Open questions, decided

None of these should stay open in a spec that is being implemented now.
R1 remains a measured go/no-go; it is not a reason to leave the questions
unanswered.

### (a) Does shared WAL across an App Group work between a File Provider
extension and its host?

**Decision.** Shared WAL is the build target. R1 remains the go/no-go
measurement on entitled fixtures, then on the real extension when SCR-0004
lands. R20 stays as the fallback, not as a coequal architecture. Stop
treating the literature disagreement as a design fork.

**Reasoning.** The mechanism is specified, not mysterious. WAL needs a
local filesystem, same-host processes, and a writable directory for
`-shm`. An App Group container is that directory; Apple documents that
group-entitled processes may read and write it and may use POSIX shared
memory and locks. Gemini's "industry standard" overclaims; `claude-local`'s
INSUFFICIENT_EVIDENCE is about the *File Provider pairing*, not about WAL.
A generic sandboxed three-process fixture (R1 / Assumption 4) settles
directory-write and `-shm` visibility. It does not settle
`fileproviderd`'s sandbox profile — that is why the fixture is re-pointed
when SCR-0004 lands, and why AC11 is a review gate. Nextcloud's XPC choice
is evidence they wanted a control plane, not evidence that WAL corrupts.

**Cost if wrong.** R20: every reader becomes an IPC client, and SCR-0007
Assumption 1 already names the load-bearing change (a row committed before
the first byte becomes a cross-process round trip whose failure mode is
*the host is not running*, which is the normal case when `fileproviderd`
launches the extension). That is why R1 runs first. It is not a reason to
design two stores.

**Spec edit.** Replace the first Open-question bullet with a Decisions
entry:

> Shared WAL in the App Group container is the shipped shape. R1 is a
> go/no-go measured on signed, sandboxed, group-entitled fixtures (then on
> the real extension), not a research question. Literature will not resolve
> it. R20 remains the fallback if and only if that verdict is
> `fallback-XPC`.

### (b) Is the ~24.86 KB/s background write throttle real, and does a
`fileproviderd`-hosted extension ever count as that class?

**Decision.** Do not design to it. Do not put 24.86 KB/s, or any throttle
derived from it, in R3, R15, AC4 or AC5.

**Reasoning.** The number has no Evidence Table row. Its `[cite: 15]` is an
unattributed `vertexaisearch` redirect. Gemini scopes it to *background
inactive applications*. A File Provider extension instantiated to service a
Finder request is not that class: `fileproviderd` is a launchd daemon, and
the extension is loaded to handle work. App Nap I/O throttling is real for
idle *apps*; applying this figure would make AC4 (200 tx/s) and a 100k-item
first sync impossible by construction, which is a good reason to suspect
the number rather than a reason to shrink the product. If a write-rate kill
exists, R1 / AC4 on a real extension is how it shows up.

**Cost if wrong.** If a throttle that low applies to this extension, the
product cannot sync a 100k domain in-process at all and R20 does not help
(XPC still writes). The response would be batching and a slower enum, not
a constant copied from gemini. Measure, don't encode.

**Spec edit.** Delete the second Open-question bullet. Add to Decisions:

> The ~24.86 KB/s figure is unused. R1 records the sustained write rate we
> actually get. No requirement is derived from that number.

### (c) Does a stored Drive `startPageToken` ever expire?

**Decision.** Google's current REST reference says it does not expire.
Keep R7's validity flag for *invalidation*, not for a TTL we invent. Do
not refresh-on-age. Do not full-re-enumerate because a token is old.

**Reasoning.** `changes.list` (`nextPageToken`, `newStartPageToken`) and
the `startPageToken` field description, retrieved 2026-08-15: "The page
token doesn't expire." Same sentence on `getStartPageToken`. That is
first-party and current (`changes.list` page updated 2026-07-07). The
`perplexity.md` "does not expire" line that `SYNTHESIS.md` flagged as
undocumented is, as of this reading, documented. Tokens can still become
*invalid* (account reset, a 400/404 whose body names the token) — that is
SCR-0005 clause 17, already written, and it is why the validity flag is
not dead weight. History retention (how far back `changes.list` will
walk) is a different question and belongs to SCR-0005, not to this schema.

**Cost if wrong.** If tokens do start expiring on a TTL, R7's flag lets
0005 mark them invalid without a migration, and clause 17 already
re-obtains. Cost of assuming they expire when they don't: unnecessary
`syncAnchorExpired` and a 100k re-enumeration cascade (0005 Risks).

**Spec edit.** Replace the third Open-question bullet with:

> Drive's `changes.list` / `getStartPageToken` reference states the page
> token does not expire (read 2026-08-15). R7's validity flag remains, for
> invalidation (SCR-0005 clause 17), not for age. No TTL is stored.

### (d) What write volume does a 100k-item initial enumeration generate?

**Decision.** Bound it from Drive's page size and R15, do not wait for
SCR-0005. 100k short inserts are comfortable against AC5's 16 MB *if*
checkpoints can complete. The hazard is overlapping readers during first
sync, not row count. Close this question into finding 4's AC5 reader arm.

**Reasoning.** `files.list` `pageSize` ≤ 1,000 ⇒ ~100 pages. Payload is
on the order of 100k × a few hundred bytes, tens of MB of database, not
of WAL, if autocheckpoint runs. One-row-per-tx is 100k commits; batched
pages are ~100. R15 already requires short commits. Continuous writes
mean the quiescence checkpoint **does not fire during first sync** — only
`wal_autocheckpoint` does. That is fine until a reader holds a snapshot
(working-set enumerator, host popover, the other domain). That is
finding 4, not a number we learn later.

**Cost if wrong.** If a real first sync writes substantially more (every
change, every permission, every revision) the WAL bound trips. The
response is a lower autocheckpoint threshold or more aggressive TRUNCATE
between pages, not a schema change. AC5's reader arm is what tells us.

**Spec edit.** Replace the fourth Open-question bullet with:

> A 100k-item first sync is in scope for the WAL bound. Enumeration
> writes are short and, where possible, batched per Drive page.
> Quiescence checkpoint does not apply during it. The bound holds only if
> readers do not starve checkpoints (R15, AC5 reader arm). Not deferred
> to SCR-0005.

---

## Apply order (this spec is being implemented now)

1. Domain-scoped keys and a nullable `fileId` on transfers (findings 1–2)
   before any migration is captured as v1. Changing these later *is* a
   migration, but it is the expensive kind: every caller and every unique
   index.
2. R4 / AC9 rewritten for `accounts`, `purgeDomain`, and a non-closed
   table list (finding 3) before the host type is generated.
3. `purgeDomain` as tombstone-then-batched-delete (the exception section),
   not as a host `DELETE` after `removeDomain`.
4. R15 / AC5 reader arm and `TRUNCATE` / `journal_size_limit` (finding 4)
   before anyone treats AC5 green as "WAL is bounded."
5. Pin SQLite ≥ 3.51.3 or record the WAL-reset fix in the spike (finding 6)
   before the spike verdict is written.
6. Drop `pauseDomain` from R13 (finding 5) — one-line, do it in the same
   edit.

Do not treat the in-family Review record at the bottom of the spec as
having settled the spike design. This pass is the out-of-family re-run
that record asked for.
