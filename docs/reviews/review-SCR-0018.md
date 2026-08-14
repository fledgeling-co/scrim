# Out-of-family spec review — SCR-0018

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the in-workflow review agent for this spec died on gateway
exhaustion (`no-eligible-account / over_reserve`), so this spec was never reviewed.
Codex, the fleet's designated out-of-family reviewer, is rate-limited until 2026-08-20.
This lane is not Codex but it IS out of Claude's family, which is the property the gate
was buying. Recorded as a substitution, not as the original gate.
**Date:** 2026-08-15

```
I'll check the cited sources against the spec so I can refute specific clauses, not just argue from the text.The spec cites several research docs and sibling specs — I'll read those next and check whether the claims actually hold.- **A7 vs 3/4/10/12** — A7 classifies the 750 GB/day upload block as `driveFull` (and clause 10/12 then send the user to Manage Drive storage). The only 403 `claude-local.md` §5.3 actually documents for “quota exhaustion” is `User rate limit exceeded`, which clause 4 maps to `rateLimited`. `spec-SCR-0007` R20 already forbids presenting that cap as Drive-full. This is the R1 misroute.

- **1 vs 7/8 / AC4** — Clause 1 requires a total function onto a closed cause enum. Clauses 7–8 and AC4 require `syncAnchorExpired`, `pageExpired`, and a disconnected domain to produce *no* cause. AC4 also treats `.pageExpired` and `.syncAnchorExpired` as two inputs; they are the same raw value (`-1002`) per `spec-SCR-0005`.

- **4 / AC2 / A3** — Clause 4 makes the 403 `reason` field load-bearing, then A3/Q1 admit the corpus does not document those reason values. AC2 therefore asserts against invented strings and passes without ever seeing a real Drive payload.

- **AC10** — No automated test can force macOS *system-initiated* eviction on demand; `evictItem` is SCR-0016’s path. The “pin set still materialized” half checks OS policy, not this feature.

- **AC8** — Asserts Google backoff (`min((2^n)+jitter)`, 32 s or 64 s), which this spec’s own out-of-scope list assigns to SCR-0007. “Monotonic growth” is false once jitter ≤1 s is included; “same `n` differs” contradicts monotonicity.

- **9 vs 10** — Grouping is one entry per cause, never per file, yet `driveFull`’s secondary action is “Show the file.” The two cited mocks disagree (`menubar-errors.html` leads with that button; `state-drive-full.html` has none). Clause 10 also says “exactly one primary action” and then lists “no action” for three causes.

- **5 / A4** — `localDiskPressure` from “observed system-initiated eviction” is a materialized-set size delta. That delta also fires for user `evictItem` (SCR-0016), unpin, and local delete, so the classifier cannot meet the “system-initiated” predicate.

- **Context ¶ Token loss** — Cites `claude-local.md` §5.1 as the reason copy names “revocation, password change and inactivity.” The source says only “valid until revoked or expired” plus issuance-limit invalidation. Password change and inactivity are not there.
```
