# plan-SCR-0014 — When Finder looks wrong

**Spec:** `docs/specs/spec-SCR-0014.md` · **Surface:** macos · **Mocks:** `settings-advanced.html`,
`settings-diagnostics.html`
**Depends on:** SCR-0001 (rows the report reads), SCR-0004 (domain add/remove and the orphan row),
SCR-0008 (the surfaces)

## Shape

Three separable things, and keeping them separate is most of the design because two of them can
destroy a user's local content if they are conflated:

1. **Collect a report** — read-only, writes one file the user chooses to save, transmits nothing.
2. **Rebuild this location** — a composition, not a documented Apple procedure. Remove and re-add
   the domain while preserving downloaded content.
3. **The launch sweep** — list *our own* domains with no account row and offer Remove. This is
   SCR-0004 clause 21a's orphan path surfaced, not a second mechanism, and it must call the same
   code.

**Rebuild is the dangerous one and the spec is right to say so.** Apple documents
`reimportItems(below:)` as the non-destructive repair for an extension whose state is inconsistent;
remove-and-re-add is our own composition on top of `removeDomain(_:mode:)`. So:

- The removal half uses `.preserveDownloadedUserData` — never `.removeAll`, which SCR-0004 clause 15
  bans from every user-initiated path and which the product source cannot even express
  (SCR-0004's build declared a two-case `DomainRemovalMode`, so `.removeAll` is structurally
  unreachable).
- **Try `reimportItems(below:)` first** and only fall through to rebuild when it does not resolve the
  condition. Reaching for the destructive composition before the documented non-destructive call is
  the wrong order, and it is the order a user pressing a button labelled "Rebuild" will get unless
  the code enforces it.
- The re-add half is SCR-0004's `add` path, including its `NSFileWriteFileExistsError` repair
  (clause 21b) — this feature calls it, it does not reimplement domain registration.

## Files

**Add — `Sources/AppCore/Diagnostics/`**

| File | Holds |
|---|---|
| `DiagnosticsReport.swift` | the bundle: schema version, per-domain row counts, error rows, anchor state, app + OS versions, the verbose-log window. **Pure, and it is what the redaction test runs against** |
| `Redaction.swift` | the boundary. No token, no `Authorization` header, no OAuth code, no file *contents*; filenames only where the spec allows and hashed where it does not |
| `VerboseLogging.swift` | the auto-expiring toggle — expiry is stored, not held in memory, so quitting the app does not silently leave it on |
| `LocationRebuild.swift` | `reimportItems(below:)` first, then the remove-and-re-add composition through SCR-0004's `DomainManaging` seam |
| `OrphanSweep.swift` | launch-time: our domains with no account row → SCR-0004 clause 21a's Remove. One code path, not two |

**Add — `Sources/AppUI/Diagnostics/`:** the Advanced and Diagnostics panes, with the save panel.

## Order

1. `Redaction` and its test — **first**, because everything the report can leak is decided here and
   the rest is assembly.
2. `DiagnosticsReport` against fixture rows.
3. `VerboseLogging`.
4. `LocationRebuild`.
5. `OrphanSweep` (it is a thin call into SCR-0004).
6. The two panes.

## Tests (`Tests/AppCoreTests/Diagnostics/`)

- **Redaction is the criterion that matters.** Seed the store with fixture secrets — a refresh token,
  an access token, an OAuth code, an `Authorization` header string — generate a report over rows
  containing all of them, and assert each fixture string appears **zero** times in the serialized
  output. Plus a positive control: a known non-secret field *does* appear, so a test over an empty
  report cannot pass. This is the same shape SCR-0002's A13 uses and for the same reason.
- **Nothing is transmitted.** A source scan over this feature's files finds no `URLSession`, no
  `NWConnection` and no upload path, with a positive control that the scan matched the feature's
  files at all.
- **Rebuild order.** With a fake `DomainManaging`, an inconsistent-state fixture issues
  `reimportItems(below:)` **before** any `removeDomain`, and issues no `removeDomain` at all when the
  reimport resolves it. When it does not, the removal uses `.preserveDownloadedUserData` and the
  re-add carries the same identifier.
- **The sweep calls SCR-0004.** Assert it issues clause 21a's remove-only action and **no** `add` —
  re-adding an orphan recreates the orphan, which is the defect an out-of-family review found in
  SCR-0004's original clause 21.
- **Verbose logging expires** across a simulated relaunch: the window is read from storage, not from
  a live timer.

## Boundaries stubbed, and why

| Boundary | Protocol | Unverified until |
|---|---|---|
| `reimportItems(below:)` | `DomainManaging` | a registered domain on a device |
| `NSSavePanel` | a save-destination closure | a signed build |
| Real inconsistent domain state | — | device; the condition cannot be manufactured under `swift test` |

## Carried decisions

The report is saved, never sent — the spec's own framing, and the source scan is what keeps it true
as the feature grows. Rebuild preserves downloaded content in both arms; there is no path in this
feature that frees disk, because that is SCR-0016's and conflating them is how a repair button
deletes a user's offline files.
