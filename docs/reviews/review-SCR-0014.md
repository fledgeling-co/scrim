# Out-of-family spec review — SCR-0014

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the in-workflow review agent for this spec died on gateway
exhaustion (`no-eligible-account / over_reserve`), so this spec was never reviewed.
Codex, the fleet's designated out-of-family reviewer, is rate-limited until 2026-08-20.
This lane is not Codex but it IS out of Claude's family, which is the property the gate
was buying. Recorded as a substitution, not as the original gate.
**Date:** 2026-08-15

```
I'll read the spec's cited sources and mocks first so I can refute clauses against evidence rather than the spec's own wording.Next I’ll check the cited SDK headers and the related specs, because several clauses look like they overclaim or contradict each other.I have the SDK. Next I’ll check the cited header lines against what the spec claims they say.- **R16** — Cited header says `importDomain` is for data “previously managed without a file provider” (`:373–376`) and that remove-and-re-add is for when you are “not interested in preserving the data cached on disk” (`:420–421`); the preserve-data repair on the same page is `reimportItems`. R16 still sequences remove + `importDomain` as the rebuild.

- **Summary** — Calls that sequence “the documented repair” for ghost domains left by uninstall/OS upgrade. `perplexity.md` §2 is FlohGro leftovers from *other* apps and only “possibly offering” a reset; Out of scope then excludes those domains and uninstall cleanup.

- **R18** — “Mode 2 is the superset because every dirty item is materialized” is not in `NSFileProviderManager.h:20–31` (dirty vs downloaded are separate sets) and contradicts `gemini.md` (`.preserveDirtyUserData` for unsynced edits). A dataless rename/delete is dirty and not downloaded.

- **R16(e) / R21** — Persist runs *after* `removeDomain` returns; R21 only sees that write. A crash during (d) strands the relocated tree with no URL. Risks require the write “before removal is acknowledged,” which this order cannot do.

- **AC6** — Control is unchecked, so stubbing `requestDiagnosticCollection` to error never calls it; byte-identical bundle + no alert passes without exercising R12. Also requires both macOS 14 and 15.4+ in one criterion.

- **AC1** — “Network sniffer records zero outbound from app or extension” cannot be asserted on a live domain with ≥1 synced item: the extension / `fileproviderd` / token refresh already emit traffic, and “the duration” is undefined.

- **R8** — “R5–R7 are enforced by allowlist” is false for a token interpolated into a log string (own Risks). Cited CP §4 Pino `redact` is a denylist — new fields are *included* by default, the opposite of R8.

- **R23** — Launch-time stale-domain list + Remove is a third affordance, absent from the summary’s two recoveries and from `settings-advanced.html`. Out of scope already names “Uninstall-time domain cleanup.”
```
