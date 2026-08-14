# Out-of-family spec review — SCR-0002

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the in-workflow review agent for this spec died on gateway
exhaustion (`no-eligible-account / over_reserve`), so this spec was never reviewed.
Codex, the fleet's designated out-of-family reviewer, is rate-limited until 2026-08-20.
This lane is not Codex but it IS out of Claude's family, which is the property the gate
was buying. Recorded as a substitution, not as the original gate.
**Date:** 2026-08-15

```
I'll check the cited sources and the spec's own out-of-scope claims before scoring defects.Checking cited research sections and the spec's claimed sources against what they actually say.- **R23–R24** — Scope creep and a contradiction with the Summary/Out of scope: this feature forbids creating an `NSFileProviderDomain` and any Drive call beyond token endpoints, but these clauses require the (non-existent) extension to return `NSFileProviderError.notAuthenticated` and to call `NSFileProviderManager.signalErrorResolved` / `signalEnumerator`. Nothing in A1–A15 asserts either, so both can ship unimplemented.

- **A7 / R13–R14** — A7 claims to assert the cold-process Keychain contract under `swift test` with no Keychain. An in-memory double can pass only by sharing memory across instances, which R14 forbids. The real contract is unassertable; the test is vacuous.

- **A10 vs R21** — R21 requires full jitter; A10 requires recorded delays to be non-decreasing. Full jitter samples `[0, cap]` and can decrease, so the pair is unsatisfiable.

- **A14** — Needs a post-reboot read by “a process running under the shared access group” with the app never launched. This feature has no File Provider extension (or any other access-group process), so there is no actor for the check.

- **Q1 (and Context “Scope class”)** — Cites `openai-gpt56.md` §1.11 as establishing that full `drive` is restricted and forces an annual assessment. §1.11 never classifies `drive`; Knowledge Gaps records the required scope set as `<MISSING_DATA>`.

- **Context “Auth failure is terminal” / R23** — Cites `claude-local.md` §1 for `notAuthenticated` / `serverUnreachable` alert-and-stop. §1 never mentions those errors; the quoted sentence is §2.1 and is a `fetchContents` contract term, not a rule for all “Drive-facing calls”.

- **A11** — Two concurrent callers in one `swift test` process can pass with an in-process lock and never exercise R18’s App Group advisory file lock or a second process.

- **R12** — Requires the entitlement set on “the future FP extension target”. That target does not exist here (SCR-0004). The clause is vacuous or scope creep.
```
