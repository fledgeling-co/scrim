# plan-SCR-0018 — The four things that actually go wrong

**Spec:** `docs/specs/spec-SCR-0018.md` · **Surface:** macos · **Mocks:** `menubar-errors.html`,
`state-rate-limited.html`, `menubar-signed-out.html`, `auth-repair.html`
**Depends on:** SCR-0001 (error rows), SCR-0002 (auth state), SCR-0008 (the surfaces that render this)

## Shape

This feature is one pure function and a set of surfaces, and keeping it that way is the entire
design. **The classifier is `(Drive status, Drive error body, transport error, local errno) → Cause`,
with `Cause` a closed enum of five: `signedOut`, `driveFull`, `rateLimited`, `localDiskPressure`,
`offline`.** No call site classifies inline; every path that can fail hands its raw failure here.

Two properties the spec makes load-bearing, and both are easy to lose:

1. **Three of the five are not faults.** Rate limiting, automatic eviction and offline are normal
   operation, and `DESIGN.md` is explicit that presenting them as errors generates support load for a
   system working correctly. The `Cause` type therefore carries an `isFault` flag that the surfaces
   branch on — so "is this an error?" is answered once, by the classifier, rather than by each view
   deciding how alarming to look.
2. **`notAuthenticated` stops the system retrying until it is re-triggered.** The repair screen is
   therefore not a notification, it is the restart mechanism. That makes
   `signalErrorResolved` / `signalEnumerator(.workingSet)` this feature's to own and emit —
   SCR-0002 R24 originally assigned it to SCR-0004, which never accepted it, while SCR-0006 clause 18
   assigned it here; the gap meant a domain would stay `notAuthenticated` after a successful sign-in
   until something unrelated happened to signal.

## Files

**Add — `Sources/AppCore/Failure/`**

| File | Holds |
|---|---|
| `Cause.swift` | the closed five-case enum, each with `isFault`, a stable diagnostics key, and the single action it offers |
| `FailureClassifier.swift` | the pure classifier and its exhaustive table; the **only** place a raw failure becomes a `Cause` |
| `RecoverySignaller.swift` | `signalErrorResolved` + `signalEnumerator(.workingSet)` on recovery, behind a protocol so it is assertable without a domain |
| `ErrorRowStore.swift` | reads SCR-0001's `errors` rows, deduplicated to **one row per condition per domain** (SCR-0001 needs `unique (domain_id, file_id, class)`) |

**Add — `Sources/AppUI/Failure/`:** the four cause surfaces, each rendering its own single action.

## The classifier table is the deliverable

Every row is `(input) → (Cause, isFault)`, and the table is exhaustive over what the other specs
actually produce:

| Input | Cause | Fault? |
|---|---|---|
| `401`, or `invalid_grant` / `invalid_client` / `unauthorized_client` on 400 | `signedOut` | **yes** |
| Drive `403 storageQuotaExceeded` | `driveFull` | **yes** |
| Drive `403 userRateLimitExceeded`, `429` | `rateLimited` | no |
| Local `ENOSPC` | `localDiskPressure` | **yes** |
| Automatic eviction | `localDiskPressure` | **no** — same cause, different fault flag |
| No route to host, connection failure | `offline` | no |

**The eviction / `ENOSPC` pair is the one to get right**, and SCR-0009's review already flagged it:
this classifier derives `localDiskPressure` from *either*, and only one of them is a fault. If the
two cannot be distinguished at the input, that is a defect here — not a reason for SCR-0009 to badge
eviction, which `DESIGN.md` forbids.

## Order

1. `Cause` + `FailureClassifier` + the exhaustive table test. Everything else consumes them.
2. `ErrorRowStore` with the dedupe assertion.
3. `RecoverySignaller`.
4. The four surfaces.

## Tests (`Tests/AppCoreTests/Failure/`)

- **The table, exhaustively**, asserting `Cause` *and* `isFault` per row. Plus a **closure test**:
  every `Cause` case is produced by at least one input, so a case cannot be added and left
  unreachable.
- **Non-faults produce no error presentation.** A `rateLimited` and an `offline` cause each render
  the normal-operation surface and specifically **not** the attention surface — the assertion that
  enforces `DESIGN.md` rather than restating it.
- **Recovery signals exactly once.** On transition out of `signedOut`, `signalErrorResolved` and
  `signalEnumerator` are each issued once, with the **working-set container identifier** — per-container
  signalling is ignored on a replicated extension (`NSFileProviderManager.h`), which SCR-0005 and
  SCR-0009 were both corrected for.
- **Dedupe:** twenty failures of one class in one domain produce one row, and the same class in a
  second domain produces a second row.

## Boundaries stubbed, and why

| Boundary | Protocol | Unverified until |
|---|---|---|
| `signalErrorResolved` / `signalEnumerator` | `RecoverySignalling` | a registered domain (SCR-0004) |
| Real Drive error bodies | fixtures | a live account under real quota and rate pressure |
| `ENOSPC` versus eviction at the source | — | SCR-0006 / SCR-0016 produce them; if they arrive indistinguishable, fix it there |

## Carried decisions

The needs-attention **badge** set is SCR-0009 clause 8's and is *not* this spec's cause set — three
causes (quota, `ENOSPC`, open conflict on the original), and revoked authorization is deliberately
excluded there because it is account-level and would badge every item in the domain at once.
SCR-0018's earlier claim that SCR-0009 "consumes clause 15's set" was struck. Retry machinery belongs
to SCR-0007; this feature classifies and presents, and SCR-0010 R13 enqueues `retryTransfer` rows
directly rather than delegating here.
