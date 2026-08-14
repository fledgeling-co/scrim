# Out-of-family spec review — SCR-0003

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the in-workflow review agent for this spec died on gateway
exhaustion (`no-eligible-account / over_reserve`), so this spec was never reviewed.
Codex, the fleet's designated out-of-family reviewer, is rate-limited until 2026-08-20.
This lane is not Codex but it IS out of Claude's family, which is the property the gate
was buying. Recorded as a substitution, not as the original gate.
**Date:** 2026-08-15

```
I'll read the full spec and the sources it cites so I can refute actual clauses, not the summary.Checking the cited sources against the spec’s claims — that’s where false citations and contradictions usually hide.- **AC15 ↔ R15 / A1** — `/sign ?in/i` bans the mock and `MARKETING-FEATURES.md` line “the moment you sign in”; keep the sourced copy and the test fails, drop it and you cut the row the page is required to map to.
- **R15 ↔ R18** — R18 freezes the present-tense headline “Your whole Drive, taking up nothing”; R15 forbids any tense that asserts shipped behaviour to a reader who has not downloaded anything.
- **R20 / OQ2 / AC4** — OQ2 calls a missing artifact “the one blocker”; R20 allows a documented holding `https://` URL; AC4 only rejects `#`. The download CTA passes with no binary.
- **R5+R6 ↔ R3** — footer must link `/privacy` and `/terms` whose drafts collect “Account email addresses” and process data “to sign you in”; content rewrite is out of scope, so the account-system denial and the legal copy are specified to ship together.
- **R3** — cites DESIGN.md “what the interface must never imply” for removing Sign in; that list is quitting-sync, Docs-as-files, Free Up Space vs Keep Offline, and conflicts. No sign-in clause.
- **Summary / R15** — “eleven” `spec'd` rows; the table has ten. Risks then says the file “has zero rows.”
- **AC8** — listed among automatable criteria 1–19, then incompletes pass only after “a recorded manual measurement.”
- **R4 / OQ4 / AC16** — Support must be the monitored address OQ4 has not named; AC16 accepts any `mailto:`.
```
