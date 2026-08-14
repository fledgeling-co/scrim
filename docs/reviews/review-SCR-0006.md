# Out-of-family spec review — SCR-0006

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the in-workflow review agent for this spec died on gateway
exhaustion (`no-eligible-account / over_reserve`), so this spec was never reviewed.
Codex, the fleet's designated out-of-family reviewer, is rate-limited until 2026-08-20.
This lane is not Codex but it IS out of Claude's family, which is the property the gate
was buying. Recorded as a substitution, not as the original gate.
**Date:** 2026-08-15

```
I'll check the spec's cited sources and nearby clauses before calling anything a defect.The citations are the part I need to check against the actual files.The header citations and a few research claims look load-bearing — I'll verify those next.- **clause 8 / clause 9** — Version mismatch is not a table row, so clause 9’s catch-all returns `NSXPCConnectionReplyInvalid` and the system retries forever — the exact loop the taxonomy warning says to avoid. AC9 cannot catch it on a device: the header this spec cites (L334) says `requestedVersion` is always nil. If Apple ever populates it, the returned `contentVersion` is UTF-8 `headRevisionId` while Assumption 1 / SCR-0005 stamps `md5Checksum` first, so every checksummed blob fails or loops.

- **clause 12 / AC10** — AC10 requires a planted stranded file to vanish on `init`; clause 12 refuses anything younger than 60s. The 60s “cannot destroy in-flight” claim is also false against AC4’s ≥5 GB fetch, which stays in-flight far longer than 60s.

- **clause 4 / clause 8 / clause 9** — The only specified call is `files.get?alt=media`, a byte stream. It cannot “report the file trashed/removed” (clause 9 → `noSuchItem`) and does not carry `headRevisionId` of “the bytes actually downloaded.” `claude-local.md` §5.4 is a stored-metadata mapping, not a claim the media response includes that field.

- **AC4** — No numeric ceiling is given. `docs/TESTING.md` only hosts `swift test` over AppCore, which cannot `footprint` the extension process. “Does not change when the fixture doubles” has no tolerance. §6.3 is a profiling note with `<MISSING_DATA>` / `<CONFLICTING_EVIDENCE>`, not a bound a test can assert.

- **clause 18** — Cites L378–379 for backoff-until-signalled; those lines are `NSFileReadNoPermissionError`. The quoted sentence is L383–384 and means the *system* is signalled via manager APIs. SCR-0005 §25 only pauses a poll loop; SCR-0018 Q3 is explicitly unsettled. No AC, so “registers interest” is a no-op.

- **AC2** — This spec’s own evidence already calls the `volumeIdentifier` vs `temporaryDirectoryURL()` check a tautology. It does not test the header contract it quotes (L345: same volume as the **user-visible** URL). The grep gate is the only half that can fail.

- **AC1** — “Block until the download completes” is XNU’s dataless pause (WWDC21 10182), not `fetchContents`. Finder and “a sandboxed app” have no harness in `docs/TESTING.md`.

- **Assumption 3 / context (Workspace)** — Context says Workspace files “are also not evidence for any decision *inside* this feature,” then Assumption 3 uses their missing checksum to disable `md5Checksum` on the binary path they never take (clause 15).
```
