# spec-SCR-0003 — Port the marketing page into apps/web

**Status:** Triaged · **Surface:** web · **Pipeline:** web-pipeline · **Priority:** P2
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
carries eleven feature rows, every one of them at status `spec'd` and none at `shipped`. The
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
  (SCR-0015), so the how-it-works panel 3 promise ("downloads in the background, resumes after a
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
- **R3.** The nav "Sign in" link in `marketing-hero.html` is **removed**. There is no account
  system, and the pricing mock's own footnote says "No account needed to try it" — shipping a
  sign-in affordance implies a product that does not exist (DESIGN.md, "what the interface must
  never imply").
- **R4.** Nav "Support" resolves to a `mailto:` on the monitored support address (see OQ4), not a
  stub page. It is an `<a>`, not a `<Link>` (CP §3).
- **R5.** The footer links `/privacy` and `/terms` and is present on `/`, `/privacy` and `/terms`.
- **R6.** `/privacy` and `/terms` keep their existing draft content but are restyled onto the
  shared layout and footer. Their content is not rewritten in this feature (see OQ2).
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
  eleven rows are currently `spec'd`, meaning "a spec exists and nothing is built" — so no sentence
  may be written in a tense that asserts shipped behaviour to a reader who has not downloaded
  anything. No row is added, and **no row's status is advanced to `shipped` by this feature**, since
  that vocabulary is reserved for a merged feature (`docs/MARKETING-FEATURES.md`, Status vocabulary).
  A claim with no row is cut, not accommodated by writing a row for it.
- **R16.** The Pro bullet "Exported copies of Google Docs" is reworded to name the limit: export is
  a separate read-only copy, capped at 10 MB per file (SYNTHESIS.md; matching the "Google Docs that
  don't lie" row in `docs/MARKETING-FEATURES.md`). It must not read as offline
  editing of a Google Doc (DESIGN.md, "must never imply"). Subject to R26 — if the Pro column does
  not ship, this bullet does not ship either and the constraint moves to wherever export is named.
- **R17.** Claims whose mechanism is not yet settled are marked as forward-looking or cut. The
  how-it-works panel 3 sentence about background download, restart-resume and never being evicted
  depends on SCR-0015; ship it only if it is stated as what Scrim does when the folder is kept
  offline, and cut "never removed to save space" if SCR-0015 has not landed.
- **R18.** Headings stay claims rather than labels (DESIGN.md, Writing). The hero headline "Your
  whole Drive, taking up nothing" and section headings are kept from the mocks.
- **R19.** The compatibility line reads the real artifact's values: macOS version floor, both
  architectures, and the actual download size. The mock's `8.4 MB` is a placeholder and must not
  ship unverified.

**Download and analytics**

- **R20.** The hero and free-tier download buttons point at a single download URL sourced from one
  constant (an env var per BP §13, added to `.env.example`). If no signed artifact exists yet, the
  button links to a documented holding target rather than `#` — a dead `#` CTA is the one thing the
  page exists to avoid (see OQ1).
- **R21.** Each CTA click emits the `cta_click` event with the section as a property, via the
  `@vercel/analytics` instance already mounted in the root layout (`docs/LAUNCH.md` § Analytics
  events). No other events are added.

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

## Acceptance criteria

A test could assert each of these.

1. `GET /` returns 200 and its HTML contains the hero headline, the three how-it-works headings,
   and both plan names.
2. Playwright at viewport 390×844 and 1440×900, on `/`, `/privacy`, `/terms`:
   `document.documentElement.scrollWidth <= window.innerWidth` (R24).
3. `/privacy` and `/terms` each return 200, render an `<h1>`, and are reachable by clicking a
   footer link from `/` (R5, R6).
4. The download control's `href` is an absolute `https://` URL, is not `#`, and is identical in the
   hero and the free plan (R20).
5. Clicking a CTA records one `cta_click` event with a non-empty section property (R21).
6. A grep over `apps/web/app/**` and web components finds zero matches for
   `#[0-9a-fA-F]{3,8}\b`, `rgb(`, `hsl(` outside of `globals.css` token definitions (R9).
7. `pnpm --filter @scrim/design-tokens check` exits 0 after the palette update (R8).
8. An automated contrast pass (axe-core, or a computed-style walk) reports zero AA violations on
   all three routes with `data-theme="light"` and again with `data-theme="dark"` (R23, R11).
9. axe-core reports zero violations of `heading-order`, `link-name`, `button-name`,
   `landmark-one-main` and `region` on all three routes (R25).
10. With `data-theme` unset and `prefers-color-scheme: dark` emulated, the computed
    `backgroundColor` of `body` equals the dark `--paper` value; with `data-theme="light"` forced
    under the same media state it equals the light value (R10).
11. A Lighthouse mobile run against `next build && next start` reports LCP < 2500 ms on `/` (R22).
12. No request to a font host appears in the network log for `/` (R13).
13. With `prefers-reduced-motion: reduce` emulated, no element on `/` reports a running animation
    or transition on load (R14).
14. Every claim sentence rendered on `/` has a corresponding row in `docs/MARKETING-FEATURES.md`
    (manual review gate, checked at code review — R15).

## Out of scope

- Auth, accounts, billing, Stripe, trial provisioning. The Pro CTA is a link to a documented
  destination, not a checkout (see OQ1).
- A blog, changelog, docs site, support knowledge base, or `/support` page.
- Writing the privacy-policy and terms **content**. Owner-reviewed legal text is a separate,
  human-owned task (`docs/LAUNCH.md` § Legal); this feature only styles and links the existing
  drafts.
- Filling in `OVERVIEW.md`. Its positioning sections are the grounding this page needs, but
  authoring them is a distinct piece of work (see OQ3).
- The Google Cloud console configuration, scope selection and verification submission itself —
  that is SCR-0002's territory. This feature ships only the artifacts the review reads.
- Domain purchase, DNS, Vercel domain attachment (`docs/LAUNCH.md` § Domain, owner action).
- The motion-variant A/B experiment named in `docs/LAUNCH.md`. One page, no variants.
- A Storybook or mock-preview app for the marketing components (BP §22 offers them; the brief does
  not ask for them).
- SEO beyond `<title>`, `<meta description>`, canonical and Open Graph tags on the three routes.

## Assumptions

- **A1.** The three mocks are the design of record for this page. Where a mock detail conflicts
  with DESIGN.md, DESIGN.md wins (as it does at R11 and R3).
- **A2.** The mocks' `920px` fixed panel width is a mock-sheet artifact, not a design constraint;
  the shipped page is fluid with a comparable max content width.
- **A3.** The two-tier pricing is shipped as shown pending the owner's answer to OQ1, because the
  mock is the only pricing artifact in the repo and `docs/MARKETING-FEATURES.md` § Pricing is an
  empty template.
- **A4.** No `/support` page is built; support routes to email (R4).
- **A5.** The site is statically rendered — no `cookies()`, `headers()` or uncached `fetch` on any
  of the three routes, which keeps them static and is most of the LCP budget (CP §3, R22).
- **A6.** A theme toggle is optional. If none ships, `prefers-color-scheme` alone drives the theme
  and R10's `data-theme` requirement is still met so that tests and a later toggle both work.
- **A7.** `@vercel/analytics` is the analytics transport; no second vendor is introduced.

## Open questions

- **OQ1.** Is the two-tier Free / $4-per-month-billed-yearly model in `marketing-pricing.html` the
  actual model, or a placeholder? *(carried from the brief)* If real, what does the "Start 14-day
  trial" button do before billing exists — a waitlist, a mailto, or is the whole Pro column
  deferred? This blocks R20 and A3.
- **OQ2.** Is there a signed, notarized artifact and a hosted URL for it yet? `docs/DEPLOYMENT.md`
  documents the sign → notarize → dmg scripts but names no release host, and no domain is
  purchased (`docs/LAUNCH.md`). R20 cannot be satisfied honestly without one.
- **OQ3.** `OVERVIEW.md` is still the unfilled template, yet CLAUDE.md makes it the grounding for
  every marketing claim. Does this feature proceed on the mock copy alone (recorded as A3), or does
  OVERVIEW.md get authored first?
- **OQ4.** Which monitored addresses go on the site — support, and the privacy contact that both
  legal drafts currently mark "replace with a monitored address before launch"?
- **OQ5.** The existing privacy draft describes account emails, sign-in and analytics; the pricing
  mock states "your files never touch our servers." Both cannot be the shipped story. Which is
  true, and which Drive scopes will be requested? Google's verification review compares the policy
  against the requested scopes (`openai-gpt56.md`), so a mismatch here is a review failure.

## Risks

- **Marketing outruns the product.** Every claim on this page describes behaviour that has not
  shipped — `docs/MARKETING-FEATURES.md` has zero rows. Publishing before SCR-0015 settles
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
