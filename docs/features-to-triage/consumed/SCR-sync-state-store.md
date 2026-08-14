# SCR-sync-state-store — the durable store both processes share

**Surface:** macos
**Pipeline:** native / logic-only
**Priority:** P0
**Source:** deep research — `openai-gpt56.md` §1.2, `claude-local.md` §1.3 (INSUFFICIENT_EVIDENCE), `gemini.md` §1

## What

The SQLite schema and access layer in the shared App Group container: item metadata, Drive page
tokens, transfer queue, pin set, conflict records and error rows — plus the ownership rule about
which process writes what.

## Why

The host app and the extension have independent lifetimes and neither may hold authoritative
state in memory; the extension can be killed and relaunched at any time. This is also the run's
one genuinely contested design point: `gemini` calls shared-WAL-across-App-Group the industry
standard, while `claude-local` returns INSUFFICIENT_EVIDENCE — no Apple documentation establishes
it is supported, and Nextcloud ships XPC for control messaging instead. Resolve empirically before
building on it. Unbounded WAL growth under sustained writes is a reported failure mode.

## Acceptance sketch

- Schema migrations run forward from an empty database and from each prior version.
- A simulated extension kill mid-transfer leaves the queue resumable with no duplicate transfers.
- Concurrent write attempts from both processes serialize without corruption or deadlock.
- The `-wal` file is checkpointed and does not grow without bound under a sustained write load.
- No credential material is stored here — tokens live only in the Keychain.
- The pin set is queryable: "what is pinned and what does it occupy" answers from one query.

## Open questions

- Shared WAL database, or XPC-only control plane with a per-process store? **Spike this first.**
- Single-writer discipline (extension writes state, host writes intent) or a transaction coordinator?
