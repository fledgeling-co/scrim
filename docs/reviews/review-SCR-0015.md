# Out-of-family spec review — SCR-0015

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the in-workflow review agent for this spec died on gateway
exhaustion (`no-eligible-account / over_reserve`), so this spec was never reviewed.
Codex, the fleet's designated out-of-family reviewer, is rate-limited until 2026-08-20.
This lane is not Codex but it IS out of Claude's family, which is the property the gate
was buying. Recorded as a substitution, not as the original gate.
**Date:** 2026-08-15

```
I'll check the cited sources and related specs against the clauses, then only report real defects.The spec is already in the prompt; I'll now check the cited research and related specs for misquotes and contradictions.Several citation and quota claims look off. I'll check the sources those clauses rest on.Checking the remaining citation claims and a few likely contradictions.- **AC6** — Validity gate is `≥2,000,000` download units from “10,000 blobs × 200”, but R3/AC1 only require `≥10,000` *items* in an `≥8`-deep tree. Folders are not downloads; a minimum-size corpus therefore fails a correct full run, and a self-computed `count × 200` makes the gate circular.

- **R5 / AC2** — `evictItem` on a root left `.downloadEagerlyAndKeepDownloaded` fails `nonEvictable` / `nonEvictableChildren` (the spec’s own cited taxonomy; SCR-0016 §11: unpin first). No clause clears the policy, so the reset breaks after the first Arm A run. AC2 then asserts “zero materialized descendants” from the local store the harness writes, so it passes after a failed evict.

- **Context (`openai-gpt56.md` line 28)** — That line is `changes.list` `pageSize` ≤ 1000, not `files.list` enumeration. The “~1,000 units for enumeration” floor is attributed to a source that does not say it.

- **Context (`openai-gpt56.md` line 22)** — Line 22 is the durable-queue pin recommendation. It does not say `evictItem` “recursively evicts” or reports `nonEvictableChildren` (that’s `claude-local.md` line 22 / §2.3).

- **AC12** — No automated test can assert “no code path reads a whole file body into memory.” Arm A has no download path, so the check is vacuously true.

- **R11 / A8** — Arm A “completion” is last-blob-downloaded (R11) *and* an unspecified “stability window” (A8, no duration). AC4/AC6 “completed run” is not operationally defined for the arm the spike exists to judge.

- **R13 / AC7 / R6** — R13 and AC7 require three completion runs and a kill run *per arm*; R6/AC4 abort all remaining Arm A work on a null gate-zero (the stated likely outcome). Those ACs are then unsatisfiable or silently waived.

- **R17** — Forces both arms’ schedulers, queues, state machines, and metric collectors into `AppCore` so they run under `swift test`. Extension RSS (AC13), `SIGKILL` (R12), `evictItem` (R5), and system-driven Arm A materialization cannot run there; R22 then discards the arms. Product architecture plus a testability claim the ACs cannot use.
```
