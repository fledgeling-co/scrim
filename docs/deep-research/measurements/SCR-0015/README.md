# SCR-0015 run records

**Empty on purpose.** No measurement run has been performed — see
`docs/decisions/recursive-offline.md` for why, and for what a run needs.

A JSON file appearing in this directory is read later as evidence, so it asserts something specific:
that a signed, entitled build registered its own File Provider domain, evicted the corpus root,
re-established the folder skeleton, asserted a clean start state, and measured one arm to completion
or to a recorded stall. `apps/macos/scripts/run-pin-spike.sh` refuses to write one when any of that
is missing, because a record from a harness that measured nothing is worse than no record.

## What goes here

- `corpus-manifest.json` — written **once** by `ScrimPinCorpus generate`, from Drive's own create
  responses. It is the only source of *B* in the harness. Regenerating it invalidates every run
  record that cites a different digest.
- `SCR-0015-armA-run1.json` … one per run, schema version 1, encoded by `SpikeRunRecord`.

## What a record carries, and why each field is there

| Field | Why |
|---|---|
| `plan` | Every parameter that could make two numbers differ — A3's window, A4's caps, A8's stability window and sampling interval. A constant compiled into a call site cannot be read back two macOS versions from now |
| `manifestDigest`, `manifestBlobCount`, `manifestFolderCount` | Two records are comparable only if they cite the same corpus |
| `hostOSVersion`, `hostModel` | Nothing here generalises across either |
| `startState` | The AC2 assertion as it was observed, including whether `evictItem` returned an error and how long the reset took. Reset time is **not** part of either arm's wall clock |
| `completion` | A8's verdict. `endedAt` is the last observed increment, not the end of the stability window |
| `gateZero` | R6/AC3/R20 — the boolean **and** the count over time. Arm A records only |
| `quota` | Call counts by operation, and every 403/429 with Drive's own `reason` string. A metric, never a verdict |
| `footprint` | RSS as segments. A kill run has two, and they are never interpolated into one |
| `duplicates` | R12's count, itemized by `fileId`, plus AC8's regressed items |
| `progressSignals` | R14's answer per arm, as a value rather than as prose |
| `assessment` | The verdict and the per-criterion outcomes, from `SpikeRunValidity` |
| `caveats` | The standing limitations, on every record. A number without them will be read as generalisable, and none of these are |

## Reading a record

- `verdict: complete` means the materialized blob count reached *B* and held it, **and** the
  download spend cleared *B* × 200 units. Both, or it is not complete.
- `verdict: incomplete` is a recorded outcome, not a failure. Its quota spend is reported and is
  deliberately not measured against the AC6 floor (A8).
- `verdict: invalid` means the measurement cannot be believed and the run is excluded from the
  median and range. The reasons say which of the three independent inputs disagreed.
- A `passed: null` criterion does not apply to that run — an arm that failed gate zero never reaches
  AC6, and reporting that as a failure would read as a shortfall rather than as the recorded outcome
  R13 and AC4 name.
