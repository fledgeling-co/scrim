# Out-of-family spec review — SCR-0017

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the in-workflow review agent for this spec died on gateway
exhaustion (`no-eligible-account / over_reserve`), so this spec was never reviewed.
Codex, the fleet's designated out-of-family reviewer, is rate-limited until 2026-08-20.
This lane is not Codex but it IS out of Claude's family, which is the property the gate
was buying. Recorded as a substitution, not as the original gate.
**Date:** 2026-08-15

```
I'll read the full spec and the sources it cites so I can refute clauses against evidence, not against the summary.The spec already flags B1/B2; I'm checking cited sources and sibling specs for citation drift, contradictions, and unassertable ACs.Several dangling references already look real — I'll check sibling specs and the research quotes before treating them as defects.- **B1** — Cites SCR-0005 cl.5 as `fileId + version + md5Checksum`. That clause is `md5Checksum` else `headRevisionId` and explicitly keeps Drive `version` out of `contentVersion`. The “`baseVersion` contains no `headRevisionId` / category error” argument is built on a formula 0005 does not use.

- **AC14 / 17a** — AC14 forbids any state where neither file carries the original name, “at each of the three rename boundaries.” After 17a’s second rename (server → conflict name, copy still at temp) the original name is vacant by design. The guard cannot pass if the protocol is followed.

- **Clause 20** — Cites SCR-0005 cl.16 as trash → `didDeleteItems`. 0005 says the opposite: trash is a re-parent reported via `didUpdate`; only permanent removal uses `didDeleteItems`. Implementing the citation auto-closes on trash, which 20 forbids.

- **Clause 11** — Overrides SCR-0005 cl.6 (`fileId` only; “never `createdTime`”) with `createdTime` then `fileId`, and defers the flip to a **Q6** this spec does not contain. Two live rules; the local tree oscillates (R4). Enumeration naming is also outside this brief.

- **Clause 13 / AC8** — Claims SCR-0011 cl.12 rejects writes before any `modifyItem`. 0011’s defensive path *is* `modifyItem` with `.contents`. AC8 then asserts that call never happens, so 0011’s required handler would fail AC8; if 0011 is unbuilt, AC8 passes by silence.

- **Clause 4 / AC13** — Requires an in-flight upload not to land on the remote file, with no cancel/redirect of SCR-0007’s `files.update`. AC13 cannot assert “does not overwrite” except as a race.

- **Clause 8** — Pins handler blocking to **R7**. This spec has R1–R6 only; 0007’s “R7” is chunk-quota, not a `modifyItem` deadline. The data-loss ordering has no specified time bound.

- **A4 / clause 17 / 17a** — A4 and cl.17 cost two `files.update`s and need no temp name; 17a requires three unconditional temp-name renames. The only mutating Drive path disagrees with itself on step count and on whether A4 holds.
```
