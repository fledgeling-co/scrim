# Out-of-family spec review — SCR-0005

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the in-workflow review agent for this spec died on gateway
exhaustion (`no-eligible-account / over_reserve`), so this spec was never reviewed.
Codex, the fleet's designated out-of-family reviewer, is rate-limited until 2026-08-20.
This lane is not Codex but it IS out of Claude's family, which is the property the gate
was buying. Recorded as a substitution, not as the original gate.
**Date:** 2026-08-15

```
I'll read the full spec and the cited sources so the review is grounded in what they actually say.The spec cites several research files and mocks — I'll check those claims against the sources, then look for contradictions and untestable criteria.Next I’ll check the cited research sections and mocks against the spec’s claims.I'll verify the SDK header quotes and a couple of remaining contradictions before ranking findings.- **Clause 5 / AC18** — Same clause puts Drive `version` in Workspace `contentVersion` (`version + modifiedTime`) and then forbids it (“does not appear in `contentVersion`”). AC18 requires a remote rename to leave `contentVersion` byte-identical, which that fallback cannot satisfy. “The system does not re-fetch contents” is also vacuous: fetch is out of scope (SCR-0006) and this feature “moves metadata only.”
- **Clause 17 / AC14** — Rejection is an HTTP `400` *or* `404` whose body names the token; AC14 says *only* a `400` discards it. A naming `404` cannot satisfy both, and that is the discriminator the spec says prevents the full-re-enumeration cascade.
- **Clause 12 / Clause 18** — `currentSyncAnchor` “returns the persisted page token … serialised”; clause 18 says an N-log or oversized-token design hands the system a store generation key, not the tokens. The thesis (“`startPageToken` **is** the `syncAnchor`”) and the overflow path define two different anchors.
- **AC1 / AC6** — Both self-declare they cannot pass or fail (blocked on OQ4 / a 100k `footprint` baseline that does not exist). Vacuous gates on a spec marked ready to plan.
- **AC4** — A Drive web-UI edit must appear in Finder within 60s on 20/20 live trials. No hermetic automated test can drive the Drive web UI or observe Finder; a zero-exceedance wall-clock bound against live Drive is not an assertable gate.
- **AC3** — “Moving it changes only `parentItemIdentifier`” contradicts clause 5, which includes `parents` in `metadataVersion`.
- **AC7** — Always requires `signalEnumerator` for `.workingSet` after a two-folder delta; clause 19 signals `.workingSet` only when an affected item is a member. The named over-signalling guard contradicts the membership rule.
- **Clause 20** — Emits `pinned`, `pending_upload` and `conflict` (and reserves `favorite`/`recent` for SCR-0015) while Out of scope assigns pinning, uploads and conflicts to other specs and the store schema to SCR-0001.
```
