# Out-of-family spec review — SCR-0016

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the in-workflow review agent for this spec died on gateway
exhaustion (`no-eligible-account / over_reserve`), so this spec was never reviewed.
Codex, the fleet's designated out-of-family reviewer, is rate-limited until 2026-08-20.
This lane is not Codex but it IS out of Claude's family, which is the property the gate
was buying. Recorded as a substitution, not as the original gate.
**Date:** 2026-08-15

```
I'll check the cited sources and related specs against the clauses so I can refute what's actually wrong, not just what looks shaky.Checking Apple’s evictItem docs and whether AC12’s badge/attention surfaces even exist yet.- **AC12 / clause 14** — Not assertable, and half of it is vacuous. Filling the boot volume does not deterministically evict *this* domain (macOS reclaims any purgeable set), Q2 admits there is no known signal, and “no error badge / attention entry” is true whenever SCR-0009 and SCR-0018 are absent — both are out of scope here. The detection rule (any unattributed materialized-set shrink) will also attribute remote deletes as “macOS freed space.”

- **AC10** — Cannot assert “exactly those two items” with `openElsewhere` and `notUploaded` from one Finder invoke: a single `evictItem` stops at the first blocker, and Q3 is still open on whether unsynced descendants even arrive as `nonEvictableChildren`. It also contradicts clause 5: “unsaved local edits” is `localChanges` / `NSFileWriteNoPermissionError`, not `notUploaded`.

- **AC9** — A grep cannot assert that a call’s *argument* is under the domain storage path, and banning every `removeItem` / `unlink` / `truncate` in `apps/macos` is not clause 1 (those APIs are legitimate for user delete, temps, domain teardown).

- **AC2 / clause 5** — “All six taxonomy rows plus one unrecognised error” cannot be satisfied. Clause 5’s table is five named reasons + `unknown`; Apple’s six-row table includes `nonEvictableChildren`, which clause 5 forbids as a reason code. One reading double-counts `unknown`; the other tests a code the spec bans.

- **Evidence (“quoting the `evictItem` reference”)** — Apple’s doc says eviction stops and may already have evicted siblings. It does *not* say “Your ‘Free Up Space’ UI must report partial success, not a boolean.” That sentence is the research author’s, then used to justify clause 3 / AC5.

- **Clauses 15–17 / AC7–AC8** — Scope creep past the brief’s feature (Finder + menu-bar `evictItem`, partial report, auto-eviction explanation). The brief left the ceiling as an open question; this adds a 5-minute LRU daemon, a pinned-exceeds-ceiling state, and two ACs. Q1 is still unsettled.

- **Clause 13** — Claims this feature owns the honest `isUploaded` contract; R3 admits the only write site is SCR-0005 / SCR-0007, and no AC here checks it. A requirement this spec neither implements nor tests.

- **AC5 / clause 9** — `performAction` is a public entry point this spec owns. It cannot yield an `EvictionRun` (fire-and-forget; completion is `Error?`), so “every entry point yields an `EvictionRun` / no `Result`-shaped completion” is false of the API the clause itself requires.
```
