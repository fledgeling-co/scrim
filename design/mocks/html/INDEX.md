# Scrim — mock inventory

Every surface, flow, variant, state, menu and action the product has. Derived from
`docs/deep-research/SYNTHESIS.md`, not invented: each row names the research fact that makes
it exist. A mock without a reason to exist is decoration.

**Naming:** `<area>-<surface>[-<state>].html`, one file per row.
**Status:** `todo` → `built` → `reviewed`.

**Review state, stated precisely.** All 40 passed a *deterministic* sweep on 2026-08-15:
horizontal overflow, duplicate element ids, and WCAG AA contrast computed with real alpha
compositing over the resolved background stack. That sweep found two token-level defects
present on **every** surface — `--muted` at 4.37:1 and white-on-`--lamp` at 3.99:1 — which is
why it exists: three eyeballed screenshots had missed both. Tokens were corrected to
`#636A73` and `#AD5615`; all 40 now report zero findings.

What has **not** happened: the judged visual pass at 1440 and 390 with real state driving.
Obscura renders at a fixed 1280×720 and its `Emulation.setEmulatedMedia` is inert, so neither
the narrow viewport nor the dark-mode render can be captured through it — that pass needs a
different engine. Rows below say `built`, not `reviewed`, and will keep saying it until then.

## The design thesis

A scrim is a theatre gauze: lit from the front it reads as a solid wall, lit from behind it
turns transparent. That is a dataless file — fully present in Finder, empty until you look
through it. The visual system is built on that one idea: **presence without weight**, and the
moment of materialization is the only place the UI is allowed to be dramatic.

The product's own asymmetry drives the interaction model: **eviction recurses, download does
not.** Freeing space on a folder is one call; filling it is a scheduled, resumable, interruptible
job. So "Free Up Space" is instant and "Make Available Offline" is a *tracked commitment* with
progress, a pre-flight size warning, and durable resume. They must not look like siblings.

## Mobbin reference ledger

Two aimed searches, images opened. Structure and density transfer; identity does not.

| Source | Took | Left |
|---|---|---|
| GoPro Quik "Saving Media 2/4" | Per-row transfer list with *distinct* per-row states (Complete / time-remaining / Waiting) and per-row cancel. Directly fixes the pending-set gap: the framework never reports queued-but-not-started work, so our own queue must render "Waiting" | The dark full-screen modal — a menu bar popover cannot take over the screen |
| Crouton "Sync Status" | A checklist that makes an invisible pipeline legible as discrete preconditions with per-row status glyphs. Maps onto our four real failure modes: auth, Drive quota, rate limit, local disk | The card-stack chrome and the reassurance copy |
| VSCO inline sync bar | Compact single-line "syncing n/m" with inline cancel — the collapsed state of the transfers panel | Photo-grid context |
| WeChat storage | Stacked segmented bar with legend for used/other/free — the quota panel shape | The calculating-99% pattern; we always know our numbers |
| Linear / Windsurf / Shade download pages | Icon-led hero, one button, explicit arch/OS compatibility line; Shade's footer download block | Their palettes and typography entirely |
| Aqua pricing | Free tier carrying the actual download CTA rather than a signup | Four-tier SaaS ladder — wrong shape for a single desktop app |

## 1 · Menu bar (host app)

The sync engine lives in the File Provider extension, not here. This app is a control plane and
an observer — it may be quit without stopping sync, and the mocks must never imply otherwise.

| # | File | Surface | Why it exists | Status |
|---|---|---|---|---|
| 1 | `menubar-icon-states.html` | Status item, 6 variants: idle · syncing · paused · error · signed-out · offline | The only always-visible surface | built |
| 2 | `menubar-popover-idle.html` | Popover, everything synced | Default state | built |
| 3 | `menubar-popover-syncing.html` | Active transfers, throughput, per-row state incl. `Waiting` | Pending set excludes new local files, so our queue is the only source of truth | built |
| 4 | `menubar-popover-paused.html` | Paused via `disconnect(reason:)` | Pause is a framework call that shows a reason in Finder, not a local flag | built |
| 5 | `menubar-transfers-expanded.html` | Full transfer list, cancel/retry per row | GoPro pattern | built |
| 6 | `menubar-pinned-roots.html` | Offline roots with per-root completion | Pin set must stay queryable — Apple's own pinning cannot report its own space | built |
| 7 | `menubar-storage.html` | Drive quota + local materialized bytes | Two different numbers; `about.get` vs `enumeratorForMaterializedItems` | built |
| 8 | `menubar-errors.html` | Attention list, grouped by kind | Auth / quota / rate-limit / disk are the four real classes | built |
| 9 | `menubar-conflicts.html` | Conflict list + keep-both resolution | Conflict copies are created, never silent overwrites | built |
| 10 | `menubar-accounts.html` | Multi-account switcher | One `NSFileProviderDomain` per Google account | built |
| 11 | `menubar-signed-out.html` | Re-auth required | Refresh tokens die; `fileproviderd` can wake the extension before the user ever opens the app | built |
| 12 | `menubar-diagnostics.html` | Sync-status checklist (Crouton pattern) | Makes the invisible pipeline legible | built |

## 2 · Settings window

| # | File | Surface | Why it exists | Status |
|---|---|---|---|---|
| 13 | `settings-general.html` | Launch at login, status-item style | Baseline | built |
| 14 | `settings-accounts.html` | Add / sign out / remove domain | Domain removal mode decides whether local files survive | built |
| 15 | `settings-accounts-remove.html` | Removal dialog with the keep-files choice | `preserveDirtyUserData` exists and users must be asked | built |
| 16 | `settings-sync.html` | Poll interval, bandwidth ceiling | Polling is the client-only baseline; interval is a real user-facing trade | built |
| 17 | `settings-offline.html` | Pin policy, local storage cap | Content policy is per-item and inherited | built |
| 18 | `settings-workspace-docs.html` | Shortcut vs export default, export format | Export is capped at 10 MB and is a conversion, not the original | built |
| 19 | `settings-advanced.html` | Diagnostics, reset integration, log export | `requestDiagnosticCollection` exists; ghost domains are a known failure | built |
| 20 | `settings-about.html` | Version, licences | Baseline | built |

## 3 · Onboarding and auth

| # | File | Surface | Why it exists | Status |
|---|---|---|---|---|
| 21 | `onboarding-welcome.html` | First run | — | built |
| 22 | `onboarding-connect.html` | Hand-off to the system browser | Embedded webviews are refused by Google with `disallowed_useragent` | built |
| 23 | `onboarding-scopes.html` | What we ask for and why | Restricted scopes need verification + an annual security assessment | built |
| 24 | `onboarding-first-sync.html` | Initial enumeration progress | First sync is the longest wait the user will ever see | built |
| 25 | `auth-repair.html` | Re-authenticate a broken domain | Item-level auth errors stop retrying until re-triggered | built |

## 4 · Finder integration (mocked as Finder renderings)

These are what the product actually *is*. They are mocked to specify our contribution — badges,
menu items, alerts — not to redraw Finder.

| # | File | Surface | Why it exists | Status |
|---|---|---|---|---|
| 26 | `finder-sidebar-location.html` | Domain in the sidebar | A domain *is* the sidebar entry | built |
| 27 | `finder-item-states.html` | Cloud-only · downloading (pie) · materialized · pinned · error · shared | One badge per category, and the system already draws two of these | built |
| 28 | `finder-context-menu.html` | Keep Downloaded · Free Up Space · Copy Drive Link · Open in Google Drive · Export Copy… · Retry · Resolve Conflict | Custom actions need a predicate or they never appear | built |
| 29 | `finder-preflight-alert.html` | "This will download 40 GB" | Pre-flight alerts are a real Info.plist feature | built |
| 30 | `finder-workspace-doc.html` | A Google Doc as a shortcut item | Docs are not blobs and must not look editable offline | built |
| 31 | `finder-conflict-copy.html` | `name (conflicted copy …).ext` beside the original | Never silently overwrite | built |

## 5 · States that are not screens

| # | File | State | Why it exists | Status |
|---|---|---|---|---|
| 32 | `state-empty-drive.html` | A Drive with nothing in it | — | built |
| 33 | `state-offline.html` | No network | Sync must degrade legibly, not alarmingly | built |
| 34 | `state-drive-full.html` | Google quota exceeded | `insufficientQuota` is a distinct framework error | built |
| 35 | `state-rate-limited.html` | Backing off | 403/429 with exponential backoff is normal operation, not a failure | built |
| 36 | `state-disk-full.html` | Local disk pressure, eviction offered | The system evicts automatically; we explain what happened | built |
| 37 | `state-partial-eviction.html` | Free Up Space partially failed | Eviction stops at the first non-evictable child — the UI must report partial success, never a boolean | built |

## 6 · Marketing

| # | File | Surface | Status |
|---|---|---|---|
| 38 | `marketing-hero.html` | Icon-led hero, one download CTA, arch compatibility line | built |
| 39 | `marketing-how-it-works.html` | The scrim idea made visual | built |
| 40 | `marketing-pricing.html` | Single desktop app, not a SaaS ladder | built |

**Total: 40 surfaces.** The `mocks` gate floor is 20; that is a floor, not the target.

## Judged visual pass — first actual look, 2026-08-15

Everything before this was a *measured* pass: contrast computed on every token in both themes,
overflow probed, layout asserted. Nothing had been **looked at**. Three surfaces were captured over
HTTP and read: `finder-sidebar-location`, `menubar-popover-syncing`, `settings-accounts-remove`.

**Defect found — the Finder row-state glyphs are one shape.** Every row in
`finder-sidebar-location.html` uses `<span class="pie">`, differentiated only by
`border-style:dashed` versus `background:var(--lamp)`. Cloud-only, partially-transferred and
on-this-Mac are therefore the same circle with different fill. SCR-0009 AC9 requires that "at 16pt
each badge is identifiable from silhouette alone in the greyscale sheet", which this cannot pass —
and it is the **second** surface with the defect, after the one an out-of-family review found in
`finder-item-states.html` (Shared and Needs-attention drawn as the same filled circle differing only
by `--cool` / `--bad`). Treat it as systemic across the mock set rather than as two incidents: the
fix is distinct silhouettes, not distinct colours.

**Minor — `menubar-popover-syncing` reports progress two ways.** Both active rows carry a progress
bar, but one reads `48%` and the other `1.2 GB · 3m`. Same state, two vocabularies, and the second
row's reader cannot tell how far along it is. Pick one, or say why direction changes it.

**Confirmed still outstanding** (all three already recorded against SCR-0004, none yet fixed in the
mock): `settings-accounts-remove.html` still shows the "Frees 2.7 GB. Everything remains in Google
Drive." copy that clause 14 requires rewritten because `.preserveDirtyUserData` does not free it all;
still shows a 2.7 GB total that clause 12 says is not computable until SCR-0016; and still shows a
"3 files" count that clause 18 says is not computable until SCR-0007.

**Not a defect — an engine gap.** The same capture appeared to show two options with no selection
control, which would be a serious affordance failure. The source has two real
`<input type="radio">` elements, one `checked`: **Obscura does not render native form controls at
all.** Recorded so the next reviewer does not re-find it as a mock bug. Suspect the engine before the
page.

**Still not done:** the judged pass at 1440 and 390 in both themes across all 40 surfaces. Obscura
renders at a fixed 1280×720 with no viewport flag, so the breakpoint work needs a different engine.
This pass looked at 3 of 40 at one width — a declared sample, not a finished review.

## The state glyphs were rebuilt as shapes, 2026-08-15

The judged pass found every item-state glyph was one 14px circle differentiated by fill or border
style — three states on `finder-sidebar-location.html`, and on `finder-item-states.html` a `--cool`
disc and a `--bad` disc that an out-of-family review had already flagged. None could survive
`DESIGN.md`'s new rule ("State is a shape, not a fill") or SCR-0009 AC9's greyscale silhouette check.

Five silhouettes now, in `_scrim.css` as `.st-*`, converted across all four mocks that used `.pie`:

| State | Silhouette | Why |
|---|---|---|
| cloud-only | hollow ring, `--muted` | the resting state, so it recedes; hollow reads apart from solid at 16px |
| transferring | `↓` / `↑`, `--lamp` | the only state with direction gets the only directional glyph — borrowed from the menu bar's transfer rows, where it already works |
| on this Mac | solid disc, `--lamp` | materialized, and the lamp is reserved for exactly that |
| kept offline | rounded square, `--lamp` | same colour as on-this-Mac deliberately: it is the same *kind* of state, and the corners are what separates them |
| needs attention | triangle, `--bad` | universally read as a warning, and unmistakable against a disc or a square |

**Shared is no longer a badge at all.** `NSFileProviderItemDecoration.h` says the `Sharing` category
renders as a **string** from the `Label` key — only `Badge` and `FolderBadge` take an image — so the
mock now shows the word rather than a coloured dot that would never appear.

`.pie` is kept in the stylesheet but deliberately renders as a dotted red square, so an unconverted
mock is obviously wrong rather than quietly different.

Also corrected on that surface: the copy attributed cloud-only and downloading to `isDownloaded` /
`isDownloading`, which are **ignored** on a replicated extension. macOS infers both from the
`fetchContents` path, so we set neither and get both glyphs anyway.

## Judged visual pass, round 2 — 6 of 40, 2026-08-15

**Defect found and fixed: button labels wrapped out of their buttons, on every surface.** `.btn` had
no `white-space` rule, so a narrow action row broke "Show the file" and "Open Drive storage" onto a
second line that rendered *outside* the button's border, and clipped "Sign in" to **"Sign"** — a
button reading "Sign" makes a different promise from one reading "Sign in", and `DESIGN.md` requires
buttons to state the outcome. `onboarding-first-sync.html` had the same break on "Use Finder while
this finishes", which is what showed it was systemic rather than local. One rule in `_scrim.css` now
covers **44 buttons across the set**.

Worth noting how it was found: **no probe would have caught it.** The button boxes measured
correctly — it was the text that left them. A contrast sweep, an overflow probe and a token check all
pass on this surface.

**Open finding, not fixed here — fault treatment is inconsistent on `menubar-errors.html`.**
SCR-0018 classifies `signedOut` and `driveFull` as faults and `rateLimited` as normal operation. The
mock tints only "Signed out" with `--bad`; "Your Drive is full" renders as calm as "Google is
rate-limiting us". So a user scanning the popover sees one alarming card and two quiet ones when two
of the three need them to act. Left for SCR-0018's merge rather than restyled unilaterally, because
it turns on that spec's fault taxonomy and SCR-0018 is being built right now.

**Read clean:** `onboarding-first-sync.html` — the counter is mono and tabular, it says "about
18,400" so the estimate is marked as one (SCR-0005 clause 26), and "using 0 bytes" states the claim
the whole product rests on.

## Where obscura's captures cannot be trusted

`scripts/visual-gate.sh` measures computed styles, which are reliable. **Screenshots are not**, in
two specific and now-measured ways. Both were nearly acted on as design defects before being
measured, so they are written down rather than remembered.

- **A spread-only box-shadow ring is painted as a fill.** `marketing-pricing.html` styles its
  recommended plan as a white card with a 1px lamp border plus `box-shadow: 0 0 0 1px var(--lamp)`.
  Obscura computes `boxShadow` as `""` — the engine's signal for *not implemented* — and then fills
  the card solid orange, which makes correct 8.14:1 text look like 1.6:1 dark-on-orange. It is the
  only mock using that form; the four `box-shadow` rules in `_scrim.css` are drop shadows with blur
  and offset and render fine.
- **Some blocks are not laid out at all.** On `finder-context-menu.html` obscura reported block divs
  at 0x64 and 20x47 whose identically-marked siblings measured 238x28, which rendered as menu items
  wrapping onto three lines. `probe.js` now detects zero-width text-bearing blocks and the gate
  prints those runs as NOT MEASURABLE rather than counting them clean.
- **…and on the same surface, spaces are dropped from any row containing a floated shortcut.**
  Adding `white-space: nowrap` to `.ctx .it` — correct on its own merits, because a macOS menu
  widens rather than wrapping — cleared the zero-width boxes, so the detector above no longer fires
  here. It did not make the capture faithful: the rows carrying a `.kbd` now render "KeepOffline"
  and "FreeUpSpace" with the spaces gone, while the source plainly has them and `nowrap` does not
  remove spaces. **So the gate is now slightly over-confident about this one surface**, and that is
  written down rather than left as a silent regression in coverage. It is still the mock to check in
  a real browser.

- **No native form control is drawn at all.** Obscura renders `<input>` and `<select>` as nothing,
  so a screenshot of a settings surface shows labels with empty space beside them. Twenty-six
  controls across seven mocks are invisible this way — `settings-sync` alone has eight — which makes
  those surfaces largely unreviewable by looking. `visual-gate.sh` now lists them so the gap is
  stated rather than discovered by mistaking it for a missing control.

The rule all three cases teach: **when a capture looks wrong, measure the computed style before
changing the CSS.** Changing correct code to satisfy a broken renderer is the more expensive error, because
the result is then wrong in every real browser.

## Judged looking pass — 2026-08-15 (40 of 40)

The gates check what is computable. This records what was checked by *looking*, and at what
denominator, because a review that does not state its sample reads exactly like one that covered
everything.

**Looked at:** `menubar-popover-idle`, `menubar-popover-syncing`, `menubar-errors`,
`menubar-icon-states`, `menubar-conflicts`, `menubar-signed-out`, `auth-repair`,
`onboarding-welcome`, `onboarding-scopes`, `onboarding-connect`, `finder-item-states`,
`finder-context-menu`, `marketing-hero`, `marketing-pricing`, `settings-accounts`,
`settings-workspace-docs`, `state-rate-limited`, `state-offline`, `finder-sidebar-location`, `settings-advanced`,
`settings-sync`,
`settings-workspace-docs`, `settings-accounts-remove`, `finder-preflight-alert`, `state-empty-drive`, `onboarding-first-sync`,
`menubar-pinned-roots`, `finder-workspace-doc`, `marketing-how-it-works`, `menubar-diagnostics`,
`settings-about`, `state-drive-full`, `menubar-popover-paused`, `menubar-accounts`,
`finder-conflict-copy`, `menubar-transfers-expanded`, `settings-general` — read from the markup where obscura cannot draw the surface, because obscura draws none of their controls and a capture of them shows labels beside empty space. Sampling basis: the primary task path, then the surfaces most likely to
carry a public claim, avoiding the four a live runner owned.

**The SDK claims were then checked across the whole set, and the pre-flight one was the only
false one.** Every mock rationale making a framework claim was read against the shipping headers and
the built code: `isDownloaded`/`isDownloading` ignored on a replicated extension (`finder-item-states`),
the pending set never reporting a new local file (`menubar-popover-syncing`), `about.get` for Drive
quota against `enumeratorForMaterializedItems` for local bytes (`menubar-storage`),
`removeDomain(.preserveDirtyUserData)` (`settings-accounts-remove`), an action with no predicate
never appearing and UI-bearing actions living in a separate extension (`finder-context-menu`), and
the token needing to be readable after first unlock (`menubar-signed-out`). All hold. *Caveat: these
were checked against the header facts this project has already established and against the shipped
code, not by re-reading every header from scratch.*

**Fixed — and this one was a claim about the SDK, not about pixels:** `finder-preflight-alert`
said *"the framework lets an action declare an alert before it runs."* It does not.
`NSFileProviderUserInteractions` takes a closed set of `action` values and Keep Offline is not among
them, so no plist key produces that sheet — it is presented by the `ScrimFileProviderUI` extension
when the action runs, which is what SCR-0019 shipped. The screen was right and its rationale would
have sent the next reader looking for a key that does not exist.

**Fixed:** the status column on the syncing popover (a row with nothing to cancel was letting its
status take the cancel column's space); the scope explainer, which described a consent screen Google
will not show; the conflict badge, which painted "both kept" in the fault red; eight mocks each
inlining the window-control colours; menu items that could wrap.

**Found and recorded, not fixed:** the status-item glyph family still draws the retired weave
device, so `menubar-icon-states.html` and `StatusItemGlyphs.swift` no longer agree with the app
icon — see `ORCHESTRATOR.md`'s deferred children. `marketing-hero` and `marketing-pricing` draw the
fully-configured page and placeholder prices; both are annotated in place.

**Checked and found correct** — worth listing, because three of seven suspicions were wrong and
each would have been a damaging "fix": the two primary buttons on the errors popover are the same
colour (a red-tinted card made one look different); "Keep theirs" is blue because `--cool` is a
defined token meaning "informational, never success"; the pricing card's text passes at 8.14:1 and
only looks like 1.6:1 because obscura paints its ring as a fill.

**Verified against shipped code, and exact in both cases checked:**

- `settings-sync` offers four polling intervals with 30 seconds selected;
  `SyncSettings.offeredPollIntervalsSeconds` is `[15, 30, 120, 600]` and
  `defaultPollIntervalSeconds` is `30`.
- `settings-workspace-docs` offers four export formats; `ExportFormatChoice.label` returns the same
  four strings, character for character and in the same order.
- `finder-workspace-doc`'s export dialog offers Word (.docx), PDF, OpenDocument (.odt) and
  Markdown (.md); `ExportFormatCatalog`'s `ExportTarget` labels carry those four exactly, among the
  seventeen it declares across all source types. That file's own comment cites this mock by name.

**The pattern that emerges is worth more than either check.** The *product* surfaces and the code
were kept in step deliberately — the Swift cites these mocks by path, and the values agree. The
*marketing* surfaces were not: `marketing-hero` draws a compatibility line and a Support nav item
that `lib/site.ts` deliberately withholds, and `marketing-pricing` asserts prices `OVERVIEW.md`
refuses to publish. That is where the risk lives, and it is why those two needed annotating while
these needed nothing.

`settings-accounts-remove` is the strongest example of the discipline already being applied: it
records its own SCR-0004 clause 14 revision, greys the size and unsynced counts because neither is
computable until SCR-0016 and SCR-0007 land, and states that the shipped dialog omits both and gives
the guarantee without a number.

**Confirmed still fixed:** `finder-item-states` draws "On this Mac" as nothing, with the row
saying so — it once invented a filled lamp disc for a state macOS does not badge. Its framework
facts hold too: `isDownloaded`/`isDownloading` marked ignored on a replicated extension, and Sharing
rendered as a *string*, which is what the shipping header says even though Apple's own web page
calls it a badge image.

**One open question, not a defect** (Tier 3): `menubar-popover-syncing` offers a cancel on a
`Waiting` row, and `state-offline` does not on its queued uploads. Both are defensible — you can
cancel a queued upload while offline — but the two surfaces answer it differently, and only a
product decision settles which is right.

**The last four** — `menubar-storage`, `settings-offline`, `state-disk-full`,
`state-partial-eviction` — were reviewed after SCR-0016 merged, and are clean. They also supply a
fourth exact fidelity match: `state-partial-eviction` names its blockers as "not uploaded yet" and
"open in another app", which are `notUploaded` and `openElsewhere` from SCR-0016's frozen
`v8EvictionReasons`. `menubar-storage` explains a deliberate omission with a precise API fact —
`storageQuota` returns only `limit`, `usage`, `usageInDrive` and `usageInDriveTrash`, so a
per-service Gmail/Photos split is not obtainable and is not drawn.

**Overall.** Six fixes, three findings recorded rather than fixed (the glyph family, the immediacy
claim, the marketing surfaces' configured state), three exact code-fidelity checks, and five
suspicions that measured as wrong. The last number is the one to keep: nearly half of what looked
like a defect was the renderer or my own eye, and each would have been a damaging change.

