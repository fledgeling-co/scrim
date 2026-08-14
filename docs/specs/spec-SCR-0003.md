# spec-SCR-0003 — Port the marketing page into apps/web

**Status:** Triaged — ready to plan (OQ1–OQ5 settled in `docs/reviews/decisions-SCR-0003.md`) · **Surface:** web · **Pipeline:** web-pipeline · **Priority:** P2
**Brief:** `docs/features-to-triage/consumed/SCR-marketing-site.md`
**Mocks:** `design/mocks/html/marketing-hero.html`, `marketing-how-it-works.html`, `marketing-pricing.html` (INDEX.md §6, surfaces 38–40)

## Summary

Replace the scaffold `apps/web/app/page.tsx` with the three marketing mocks rendered as real
Next.js App Router surfaces — hero, how-it-works, pricing — plus a footer linking the `/privacy`
and `/terms` pages that already exist as drafts. The site is a **launch dependency**, not polish:
Google's OAuth verification for Drive scopes reviews a published privacy policy and a homepage
matching the requesting application before the app may leave testing mode.

Everything on the page is copy about a product that has not shipped yet. The spec's main job is
therefore to fence the claims: every public sentence traces to `OVERVIEW.md` /
`docs/MARKETING-FEATURES.md`. **Both are authored, not templates** — `OVERVIEW.md` carries the
positioning, audience and a one-line claim, each research-cited; `docs/MARKETING-FEATURES.md`
carries ten feature rows, every one of them at status `spec'd` and none at `shipped`. The
grounding therefore exists and the constraint runs the other way: the page may not make a claim
stronger than a `spec'd` row, and the two documents contain an explicit prohibition this feature
must obey — see the pricing bullet below.

## Context & evidence

- **Why it is a launch dependency.** `docs/deep-research/openai-gpt56.md` (line 455, High
  Confidence): production Drive clients using sensitive or restricted scopes require Google OAuth
  verification, and restricted-scope apps face an annual security-assessment requirement; it cites
  Google's own policy-compliance and Security Assessment pages. The published homepage and privacy
  policy are inputs to that review.
- **Claims that would be false today.** `docs/deep-research/SYNTHESIS.md` establishes that
  `files.export` is hard-capped at **10 MB** and that Google Workspace docs carry no
  `md5Checksum`, `sha256Checksum` or `headRevisionId`. The pricing mock's Pro bullet "Exported
  copies of Google Docs" is therefore a capped, lossy, read-only conversion and must be worded as
  one. SYNTHESIS.md also records that there is **no bulk download primitive** while `evictItem` on
  a directory recurses natively — how recursive offline actually behaves is an open P0 spike
  (**SCR-0019**), so the how-it-works panel 3 promise ("downloads in the background, resumes after a
  restart, and is never removed to save space") is currently unproven.
- **Pricing is prohibited copy, not an open question.** Two authored repo documents settle it in the
  same direction. `docs/MARKETING-FEATURES.md` § Pricing: "There is no pricing recommendation yet,
  and the two-tier split shown in `design/mocks/html/marketing-pricing.html` is a placeholder, not a
  decision… keep it off the site", conditioned on three things that have not happened (a commercial
  research pass with vendor-verified pricing, a distribution decision, and the OAuth scope
  decision). `OVERVIEW.md` § Market context: "Before any pricing or competitive claim reaches the
  marketing site, a separate commercial research pass has to happen." This governs R26 and A3.
- **Version floor.** Two separate sources, not one. `apps/macos/project.yml:8-9` sets
  `deploymentTarget: macOS "14.0"` — that, not SYNTHESIS.md, is where the macOS 14 floor comes from.
  SYNTHESIS.md separately says to target the **macOS 15 API set** and that Tahoe is macOS 26. Those
  two are not yet reconciled: a 14.0 deployment target with a 15 API set requires `@available`
  fencing that has not been written, and `docs/MARKETING-FEATURES.md` already marks one shipped-list
  capability (`NSFileProviderSearching`) macOS 26+ only. "macOS 14 or later" is therefore the
  *intended* floor and not yet a verified property of a build — see R19.
- **Design authority.** `DESIGN.md` — the lamp (`--lamp`) is reserved for materialization and the
  primary action; headings are claims a reader could disagree with; copy is about Drive and this
  Mac, never our sync engine; motion is semantic or cut, with reduced-motion as the baseline. Its
  "must never imply" list directly constrains this page: never imply a Google Doc is an offline-
  editable file, and never present Free Up Space and Keep Offline as opposites.
- **Repo rules.** BP §22 (design tokens have one source; never hand-edit generated token files;
  components reference `var(--color-*)`, never literal hex), BP §12 (security headers already in
  `next.config.ts`), BP §15 (Playwright e2e; assert real content, not "it rendered"), CP §3
  (App Router: `<Link>` for internal nav, `rel="noopener noreferrer"` on `target="_blank"`,
  `next/image` needs `alt` + dimensions, no `'use client'` without client reactivity).
- **Existing state.** `apps/web/app/privacy/page.tsx` and `app/terms/page.tsx` exist as drafts
  marked owner-review-required (`docs/LAUNCH.md` § Legal). Their content is not neutral scaffold: the
  privacy draft collects "Account email addresses" and processes data "to sign you in", and the terms
  draft has an `Accounts` section. `packages/design-tokens/src/tokens.mjs`
  still carries slipway scaffold placeholders (`accent: '#2f6fed'`) that contradict DESIGN.md.
  `apps/web/app/globals.css` is a five-line reset and defines **no** tokens.
  `docs/LAUNCH.md` § Analytics events names `cta_click` on the marketing hero and pricing.
  `OVERVIEW.md` and `docs/MARKETING-FEATURES.md` are both fully authored (see Summary).

**Scope added beyond the brief.** The brief asks for the three mocks ported, real copy, the download
link and the legal pages. These are deliberate additions, named so a reviewer can cut them: R8/R11
(the shared `packages/design-tokens` rewrite — a cross-surface package the brief never mentions),
R21 (analytics wiring, grounded in `docs/LAUNCH.md` rather than the brief), R25 (keyboard and
heading-order conformance, where the brief asked only for contrast), and the `<title>` / meta /
canonical / Open Graph tags admitted by the last Out-of-scope bullet.

## Requirements

**Structure and routing**

- **R1.** `/` renders, in order: nav, hero, how-it-works, pricing, footer. One route, one scroll —
  no separate `/pricing` or `/how-it-works` routes.
- **R2.** Nav "How it works" and "Pricing" are same-page anchors to the corresponding section ids.
- **R3.** The nav "Sign in" link in `marketing-hero.html` is **removed**. There is no web account to
  sign into: accounts, auth and billing are Out of scope for this site, and the only sign-in Scrim
  has is the Google OAuth flow that runs inside the macOS app after download (SCR-0002). The pricing
  mock's own footnote agrees — "No account needed to try it" (`marketing-pricing.html:25`). A
  sign-in affordance in the site header reads as a web account and promises a surface that does not
  exist. DESIGN.md's "what the interface must never imply" list is **not** the ground for this: its
  four entries are quitting-sync, a Google Doc as an offline-editable file, Free Up Space vs Keep
  Offline, and conflict resolution (`DESIGN.md:102-108`). An earlier draft of this requirement cited
  it here in error.
- **R4.** Nav "Support" resolves to a `mailto:` on the monitored support address, sourced from a
  single constant (an env var per BP §13, added to `.env.example`) — the same pattern R19 and R20
  use. It is an `<a>`, not a `<Link>` (CP §3). **OQ4 has not named that address.** Until it does the
  Support item is omitted rather than shipped pointing at an unmonitored placeholder, on the
  principle R19 states: a missing line is honest, a wrong one is not.
- **R5.** The footer links `/privacy` and `/terms` and is present on `/`, `/privacy` and `/terms`.
- **R6.** `/privacy` and `/terms` are restyled onto the shared layout and footer. Their content is
  not rewritten in this feature (Out of scope; owner-owned per `docs/LAUNCH.md` § Legal).
  **They ship behind `noindex` and are not submitted to Google's OAuth review until OQ5 is answered.**
  As written, the drafts contradict the page they are linked from: R3 removes the sign-in affordance
  because there is no account system, while `privacy/page.tsx:11,13` collects "Account email
  addresses" and processes data "to sign you in", and `terms/page.tsx:11` has an `Accounts` section.
  Restyling that pair into a linked, indexed footer is the failure this spec's own Risks section
  calls "worse than shipping no page". Restyle now; publish for review only after the drafts and the
  requested scopes agree. The restyle preserves each draft's existing "Draft — not yet reviewed"
  line (`privacy/page.tsx:9`, `terms/page.tsx:9`); that notice plus `noindex` is what makes linking a
  contradictory draft from `/` survivable, and dropping it while restyling would be a content change
  in the wrong direction. Reconciling the drafts with the scopes actually requested is **not this
  feature's to make**: the text is owner-owned (`docs/LAUNCH.md` § Legal) and the scope decision is
  SCR-0002's (OQ5).
- **R7.** All page components are Server Components. `'use client'` appears only on a component
  with actual client reactivity (the theme toggle and the analytics click handler, if built).

**Design system and tokens**

- **R8.** `packages/design-tokens/src/tokens.mjs` is updated to DESIGN.md's palette, type stack and
  radii — it is the single source (BP §22). `tokens.css` is regenerated by the package's script and
  never hand-edited; `pnpm --filter @scrim/design-tokens check` passes.
- **R9.** No literal hex, rgb or named colour appears in `apps/web/app/**` or any web component.
  Every colour resolves through a token custom property.
- **R10.** Light is defined unconditionally on bare `:root`; dark is written twice — under
  `@media (prefers-color-scheme: dark)` guarded as `:root:not([data-theme="light"])`, and again
  under `:root[data-theme="dark"]` — so an explicit toggle wins in both directions (DESIGN.md,
  Palette). No token gets its only definition inside a dark block.
- **R11.** The primary button's **foreground** is tokenised per mode; `--lamp` itself is not changed.
  Measured against the real palette (DESIGN.md § Palette line 58 and `_scrim.css:25,49`, which agree:
  light `--lamp` `#AD5615`, dark `--lamp` `#E08A3C`) on `.btn-primary` (`_scrim.css:171`, `#fff` on
  `--lamp`, at `font-size:13.5px` in the hero, so the 4.5:1 threshold applies):
  - light — `#FFFFFF` on `#AD5615` = **5.10:1**. **Passes.** No change needed.
  - dark — `#FFFFFF` on `#E08A3C` = **2.67:1**. **Fails.** `#17191C` (the light-mode `--ink`) on
    `#E08A3C` = **6.60:1** and is the fix. Note that the dark-mode `--ink` is `#ECEAE6`, which on
    `#E08A3C` is **2.22:1** and also fails — the token must resolve to the near-black value in dark,
    not to whatever `--ink` currently holds.
  - light hover — `.btn-primary:hover` swaps in `--lamp-2`, which in light is `#E08A3C`; `#FFFFFF`
    on it is **2.67:1**. The hover state fails in light for the same reason dark does and takes the
    same fix.

  So one new token (`--lamp-fg`, or equivalent) carrying `#FFFFFF` in light-rest and `#17191C`
  in dark and in any state whose fill is `--lamp-2`. The chosen values are recorded in `tokens.mjs`.
  This supersedes an earlier draft of this requirement that measured `#C4661F` — a colour that
  appears in neither DESIGN.md nor `_scrim.css` — and on that basis called for darkening the
  reserved accent. It does not need darkening.
- **R12.** The hero, panel and pricing marks are inline SVG using `currentColor` and a token-driven
  colour, matching the mocks' gauze-pattern construction. No raster hero image.
- **R13.** Type uses the native stack from DESIGN.md (`-apple-system, "SF Pro Text"`, mono
  `ui-monospace, "SF Mono"`). **No web font is loaded** — this is both the design rule and the LCP
  budget (R21).
- **R14.** Motion is limited to state changes (hover, focus). Any entrance animation is added only
  under `@media (prefers-reduced-motion: no-preference)`, with the static state as the baseline
  (DESIGN.md, Motion).

**Copy and claims**

- **R15.** Every product claim on the page maps to an **existing** row in
  `docs/MARKETING-FEATURES.md`, and no sentence claims more than that row's status supports. All
  ten rows are currently `spec'd`, meaning "a spec exists and nothing is built". Product copy still
  describes what Scrim does once installed, in the present tense the mocks and the rows' own benefit
  column already use ("Every file is listed rather than downloaded, so the whole Drive uses no
  disk") — that is a description of the product, not an assertion about availability, and R18 keeps
  those headings on that basis. What a
  `spec'd` row does **not** support is a claim about the world outside the binary: adoption or usage
  ("trusted by", "thousands of users"), availability or timeline ("available today", "shipping now",
  a date), third-party validation, or a mechanism no row states (R17 governs that last one). No row
  is added, and **no row's status is advanced to `shipped` by this feature**, since that vocabulary
  is reserved for a merged feature (`docs/MARKETING-FEATURES.md`, Status vocabulary). A claim with no
  row is cut, not accommodated by writing a row for it.
- **R16.** The Pro bullet "Exported copies of Google Docs" is reworded to name the limit: export is
  a separate read-only copy, capped at 10 MB per file (SYNTHESIS.md; matching the "Google Docs that
  don't lie" row in `docs/MARKETING-FEATURES.md`). It must not read as offline
  editing of a Google Doc (DESIGN.md, "must never imply"). Subject to R26 — if the Pro column does
  not ship, this bullet does not ship either and the constraint moves to wherever export is named.
- **R17.** Claims whose mechanism is not yet settled are marked as forward-looking or cut. The
  how-it-works panel 3 sentence about background download, restart-resume and never being evicted
  depends on **SCR-0019** (not SCR-0015, which is a spike and ships nothing); ship it only if it is stated as what Scrim does when the folder is kept
  offline, and cut "never removed to save space" if **SCR-0019** has not landed.
- **R18.** Headings stay claims rather than labels (DESIGN.md, Writing). The hero headline "Your
  whole Drive, taking up nothing" and section headings are kept from the mocks. R15 does not
  conflict with this: a present-tense description of a `spec'd` row's behaviour is permitted; what
  R15 forbids is an availability, adoption or timeline claim, and these headings make none.
- **R19.** The compatibility line is generated from one constant whose every field is read off the
  built artifact, not off the mock: the macOS floor from `apps/macos/project.yml` `deploymentTarget`,
  the architectures from `lipo -archs` on the signed binary, and the size from the notarized `.dmg`
  on disk. The mock's `8.4 MB` is a placeholder. **"Apple silicon and Intel" is equally unverified** —
  `project.yml` sets no `ARCHS`, so the binary's fatness is an assumption, and a page that promises
  Intel support for an arm64-only build is a worse defect than a wrong byte count. If no artifact
  exists (OQ2), the whole line is omitted rather than shipped with mock values; a missing
  compatibility line is honest, a wrong one is not.

**Download and analytics**

- **R20.** The hero and free-tier download buttons point at a single download URL sourced from one
  constant (an env var per BP §13, added to `.env.example`). If no signed artifact exists yet, that
  constant may hold a documented holding target rather than `#` — a dead `#` CTA is the one thing the
  page exists to avoid (see **OQ2**, which is the question that gates this — not OQ1). A holding
  target is not a download, so the constant carries its **mode** alongside the URL, and in holding
  mode the control does not say "Download for macOS": it takes the holding label ("Get notified when
  it ships", or equivalent) and the compatibility line is omitted with it (R19). A button labelled
  Download that does not download is the same defect as `#` wearing a valid href, and OQ2 stays the
  blocker either way.
- **R21.** Each CTA click emits the `cta_click` event with the section as a property, via the
  `@vercel/analytics` instance already mounted in the root layout (`docs/LAUNCH.md` § Analytics
  events). No other events are added, and the `motion_variant` property `docs/LAUNCH.md` attaches to
  every event is deliberately not implemented (Out of scope) — a named divergence from that file,
  not an omission.

**Performance and accessibility**

- **R22.** Largest Contentful Paint on the hero is under **2.5 s** in a Lighthouse mobile run
  against a production build.
- **R23.** Every text/background pair on `/`, `/privacy` and `/terms` meets WCAG AA — 4.5:1 for
  text under 18.66px bold / 24px, 3:1 for larger — in **both** light and dark.
- **R24.** No horizontal overflow at 390px or 1440px viewport width on any of the three routes.
  The mocks' fixed `920px` widths and `repeat(3,1fr)` / `1fr 1fr` grids are replaced with fluid
  equivalents that stack at narrow widths.
- **R25.** Interactive elements are reachable and operable by keyboard with a visible focus ring
  that itself meets 3:1 against its background; heading order on each route is sequential from a
  single `<h1>`.

**Pricing**

- **R26.** The pricing section does **not** ship the mock's two-tier Free / $4-per-month split.
  `docs/MARKETING-FEATURES.md` § Pricing calls that split "a placeholder, not a decision" and says
  to "keep it off the site"; `OVERVIEW.md` § Market context requires a commercial research pass
  before any pricing claim reaches the site. Neither precondition has been met. Ship the pricing
  *section* — its heading, the "No account needed to try it" footnote and the download CTA — with
  no price, no tier table and no "Start 14-day trial" button. A price appears only after the owner
  answers OQ1 **and** those two documents are updated in the same change.

## Acceptance criteria

Criteria 1–19 are automatable. Criterion 20 is explicitly a human gate and is labelled as one —
it is listed here because it blocks merge, not because a test asserts it.

1. `GET /` returns 200; its HTML contains the hero headline and the three how-it-works headings,
   and the DOM order of the five landmark sections is nav, hero, how-it-works, pricing, footer
   (R1). No price string and no "Start 14-day trial" appears anywhere in the markup (R26).
2. Playwright at viewport 390×844 and 1440×900, on `/`, `/privacy`, `/terms`:
   `document.documentElement.scrollWidth <= window.innerWidth` (R24).
3. `/privacy` and `/terms` each return 200, render an `<h1>`, are reachable by clicking a
   footer link from `/`, and each emit `<meta name="robots" content="noindex">` (R5, R6).
4. The download control's `href` is an absolute `https://` URL, is not `#`, and is identical in the
   hero and the pricing section. In **artifact mode** the control's accessible name is the download
   label and the `href` is byte-identical to the download constant; in **holding mode** the
   accessible name does not match `/download/i` and no compatibility line renders on the page (R19,
   R20). The mode is read from the constant, so the pair cannot drift.
5. With the `@vercel/analytics` beacon endpoint (`/_vercel/insights/event`) intercepted via
   `page.route`, clicking each CTA produces exactly one request whose payload names `cta_click`
   with a non-empty section property (R21). Asserting on the network beacon rather than on library
   internals is what makes this testable — the library no-ops in dev, so the test runs against the
   production build or with the beacon stubbed.
6. A grep over `apps/web/**` excluding `node_modules` finds zero matches for
   `#[0-9a-fA-F]{3,8}\b`, `rgb(`, `hsl(` or a CSS named colour. There is **no `globals.css`
   carve-out**: tokens live in `packages/design-tokens` (R8, BP §22), so a token definition inside
   `apps/web` is itself a violation (R9).
7. `pnpm --filter @scrim/design-tokens check` exits 0 after the palette update (R8).
8. axe-core `color-contrast` reports zero **violations and zero incompletes** on all three routes
   with `data-theme="light"` and again with `data-theme="dark"`. Incompletes count: axe returns
   *incomplete*, not *violation*, for text over a gradient, an image or a semi-transparent stack
   (`--lamp-bg` is `rgba(...)`), so a run with zero violations can still be hiding unchecked text.
   The criterion **is** the zero and does not pass on a manual measurement: an incomplete is cleared
   by changing the composite — flattening the stack behind the text to an opaque token — not argued
   away. A composite that genuinely cannot be flattened is carried to criterion 20 with its measured
   ratio, and this criterion is then recorded as failing for that node (R23).
9. The primary button in dark mode, and in its light `:hover` state, computes a foreground/background
   ratio ≥ 4.5:1 measured from `getComputedStyle` (R11). Asserted directly because criterion 8 will
   not exercise `:hover`.
10. axe-core reports zero violations of `heading-order`, `link-name`, `button-name`,
    `landmark-one-main` and `region` on all three routes; every interactive element is reachable by
    `Tab` and its focus ring measures ≥ 3:1 against the adjacent background (R25).
11. With `data-theme` unset and `prefers-color-scheme: dark` emulated, the computed
    `backgroundColor` of `body` equals `rgb(19, 20, 23)` (dark `--paper`, DESIGN.md line 53); with
    `data-theme="light"` forced under the same media state it equals `rgb(250, 249, 247)`. The
    expected values are literals in the test, not re-read from the page's own stylesheet (R10).
12. Five consecutive Lighthouse runs against `next build && next start`, mobile preset with default
    Lighthouse throttling (Slow 4G, 4× CPU), report a **median** LCP < 2500 ms on `/` (R22). Run
    count and throttling are pinned because a single mobile run straddles 2.5 s on noise alone.
13. No request to a font host, and no `@font-face` rule in any loaded stylesheet, appears for `/`
    (R13).
14. With `prefers-reduced-motion: reduce` emulated, `document.getAnimations()` on `/` returns an
    empty array when sampled 100 ms after `load` (R14). The sampling point is named so the assertion
    is deterministic.
15. No navigation link or button on `/` has an accessible name matching `/sign ?in/i`, and no `<a>`
    resolves to a sign-in route (R3). The assertion is scoped to interactive elements deliberately:
    the row-1 benefit column in `docs/MARKETING-FEATURES.md` reads "Every file is there the moment
    you sign in" and the how-it-works mock carries that sentence
    (`marketing-how-it-works.html:14`) — prose describing the Google sign-in that happens inside the
    app is R15-compliant, and a document-wide regex would fail the page for shipping its own sourced
    copy.
16. The nav's "How it works" and "Pricing" hrefs are `#`-anchors whose targets exist in the document
    (R2). If a "Support" item renders it is an `<a href="mailto:…">`, not a `<Link>`, and its href is
    byte-identical to the value of the single support constant R4 defines; when that constant is
    unset, no Support item appears in the nav (R4).
17. No file under `apps/web/app/**` contains `'use client'` except an explicit allowlist recorded in
    the plan (R7).
18. The hero, panel and pricing marks are `<svg>` elements; `/` requests zero raster images from the
    hero region (R12).
19. The compatibility string, if rendered, is byte-identical to the value of the single constant that
    R19 defines, and that constant is absent (with the line omitted) when no artifact is configured
    (R19). No test can prove the constant matches reality — that is criterion 20's job.
20. **Human gate, not a test.** At code review: every claim sentence rendered on `/` maps to an
    existing `docs/MARKETING-FEATURES.md` row and claims no more than that row's `spec'd` status
    supports (R15, R17, R18); the compatibility constant was read off the actual artifact (R19); the
    support address in R4's constant is the monitored one OQ4 names; and any `color-contrast`
    incomplete criterion 8 could not drive to zero is recorded here with a manual measurement at or
    above the R23 threshold for that node.

## Out of scope

- Auth, accounts, billing, Stripe, trial provisioning. The Pro CTA is a link to a documented
  destination, not a checkout (see OQ1).
- A blog, changelog, docs site, support knowledge base, or `/support` page.
- Writing the privacy-policy and terms **content**. Owner-reviewed legal text is a separate,
  human-owned task (`docs/LAUNCH.md` § Legal); this feature only styles and links the existing
  drafts.
- Filling in `OVERVIEW.md` — **already authored**, and it is the grounding this page uses rather
  than a gap this page waits on. The commercial research pass its § Market context calls for is a
  separate piece of work and is what R26 waits on.
- The Google Cloud console configuration, scope selection and verification submission itself —
  that is SCR-0002's territory. This feature ships only the artifacts the review reads.
- Domain purchase, DNS, Vercel domain attachment (`docs/LAUNCH.md` § Domain, owner action).
- The motion-variant A/B experiment named in `docs/LAUNCH.md`. One page, no variants.
- A Storybook or mock-preview app for the marketing components (BP §22 offers them; the brief does
  not ask for them).
- SEO beyond `<title>`, `<meta description>`, canonical and Open Graph tags on the three routes.

## Assumptions

- **A1.** The three mocks are the design of record for this page. Where a mock detail conflicts
  with DESIGN.md, DESIGN.md wins (as it does at R3). At R11 the two agree — both give light `--lamp`
  as `#AD5615` and dark as `#E08A3C` — and the palette is unchanged.
- **A2.** The mocks' `920px` fixed panel width is a mock-sheet artifact, not a design constraint;
  the shipped page is fluid with a comparable max content width.
- **A3.** The mock's two-tier pricing is **not** shipped (R26). Two authored repo documents settle
  this against the mock, so it is a decision rather than an assumption; it is recorded here because
  an earlier draft assumed the opposite on the false premise that
  `docs/MARKETING-FEATURES.md` § Pricing was an empty template. It is not — it names the split as a
  placeholder and lists three preconditions.
- **A4.** No `/support` page is built; support routes to email, or the nav item is omitted while
  OQ4 is unanswered (R4).
- **A5.** The site is statically rendered — no `cookies()`, `headers()` or uncached `fetch` on any
  of the three routes, which keeps them static and is most of the LCP budget (CP §3, R22).
- **A6.** A theme toggle is optional. If none ships, `prefers-color-scheme` alone drives the theme
  and R10's `data-theme` requirement is still met so that tests and a later toggle both work. If one
  *does* ship it must set `data-theme` before first paint via a blocking inline script in `<head>`;
  a client component that reads `localStorage` after hydration flashes the wrong theme, and A5 keeps
  the routes static so the server cannot know the preference.
- **A7.** `@vercel/analytics` is the analytics transport; no second vendor is introduced.
- **A8.** The download and pricing CTAs are the only two interactive surfaces on `/` besides nav
  anchors and the optional toggle, so R7's `'use client'` allowlist is at most two components.

## Decisions (formerly open questions)

Settled 2026-08-15 in `docs/reviews/decisions-SCR-0003.md`. Nothing below blocks planning, including
the one this spec previously called a blocker. Where a decision and earlier wording disagree, the
decision wins.

- **OQ1 — the two-tier model.** **Placeholder; ship priceless.** `/` carries no price, no Pro
  column and no trial. The scope question that a price would depend on has landed (full `drive`,
  Restricted on Google's 2026-07-22 table); the commercial research pass, the distribution decision
  and the CASA class have not. R26 already acts on this and needs no change.
- **OQ2 — artifact and hosted URL.** **Neither exists, and this is not a blocker.** The page stays
  in holding mode: the control must not say "Download", R19's compatibility line stays omitted, and
  the current holding target `https://github.com/fledgeling-co/scrim/releases/latest` **404s** and
  is not a publishable href. The spec's own framing was wrong — the page's launch-dependency job is
  Google's production homepage rule, which requires a description and legal links and names no
  binary. A CTA pointing at a URL that does not resolve is the same class of lie as "Download for
  macOS" on `#`; a missing control is honest.
- **OQ3 — `OVERVIEW.md`.** Already closed, unchanged. The page grounds in it as `CLAUDE.md` intends.
- **OQ4 — monitored addresses.** **None.** No product support inbox and no product privacy contact
  exist. R4 keeps the Support nav item omitted; do not publish a personal address and do not invent
  `support@scrim.app`. The legal drafts keep their placeholder and stay `noindex`.
- **OQ5 — privacy story vs "files never touch our servers".** **A false binary; answer both halves
  separately.** The scopes are full `drive` plus `openid` and `email`. Drive bytes travel
  Google↔Mac; the site itself has Vercel Analytics and no web account. So public copy ships
  *neither* the draft's account/sign-in story *nor* the mock's absolute claim. The drafts are not
  the OAuth review policy and stay `noindex` until one is written against the shipped scopes —
  Google's verification compares the policy against the scopes requested, so a mismatch is a review
  failure.

## Risks

- **Marketing outruns the product.** Every claim on this page describes behaviour that has not
  shipped — all ten `docs/MARKETING-FEATURES.md` rows are `spec'd` and none is `shipped`.
  Publishing before SCR-0015 settles
  recursive offline risks a public promise the engine cannot keep (R17), which is the exact failure
  DESIGN.md's writing rules exist to prevent.
- **Google verification is a longer pole than the site.** Restricted Drive scopes carry an annual
  third-party security assessment (`openai-gpt56.md` line 455). A published homepage does not make
  the timeline; assuming the site unblocks launch understates the dependency.
- **The privacy policy is a compliance artifact, not copy.** Shipping the current draft — which is
  scaffold text describing a product with accounts and email sign-in — into a Google review is
  worse than shipping no page, because it contradicts the requested scopes (OQ5).
- **The lamp fails AA as a button fill.** R11 changes a design token that DESIGN.md calls the
  single reserved accent. Getting the darker fill wrong flattens the value gap the whole visual
  identity depends on; the icon work already failed once for exactly this reason (DESIGN.md, "The
  device").
- **A dead or wrong download link.** The single button is the page's only job. A `#` href, or one
  pointing at an unnotarized build, converts the launch dependency into a launch embarrassment.
- **Token migration blast radius.** R8 rewrites the shared `tokens.mjs` that every surface consumes.
  Nothing else consumes it yet, so the risk is low today and rises sharply once `apps/macos` does.
- **Placeholder numbers leaking.** The `8.4 MB` size and the `$4/month` price are mock values. Both
  render as fact to a reader and neither has a source in the repo.
