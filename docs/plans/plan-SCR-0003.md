# plan-SCR-0003 — Port the marketing page into apps/web

Spec: `docs/specs/spec-SCR-0003.md` · Mocks: `design/mocks/html/marketing-{hero,how-it-works,pricing}.html`
Design authority: `DESIGN.md` · Rules: CP §3, BP §12/§13/§15/§22/§23

## Three spec premises that are now stale — and what I do instead

1. **R11's light-mode contrast measurement is wrong.** The spec measured `#FFFFFF` on `#C4661F`
   at 3.99:1. `#C4661F` appears nowhere in `_scrim.css`; `.btn-primary` uses `var(--lamp)`, which
   is `#AD5615` in light. Measured here: **white on `#AD5615` = 5.10:1 (passes AA)**; white on the
   dark lamp `#E08A3C` = **2.67:1 (fails)**; light-ink `#17191C` on `#E08A3C` = **6.60:1 (passes)**.
   So the real defect is dark mode only, and the fix is the *foreground* token, not a darker fill.
   I still add explicit tokens per R11 (`--color-lamp-fill`, `--color-on-lamp`) — light keeps the
   lamp with white, dark keeps the lamp with the near-black ink — and record every measured ratio
   in `tokens.mjs`. No hue shift, so the value gap DESIGN.md guards stays intact.
2. **`docs/MARKETING-FEATURES.md` is no longer an empty template** (spec §Context, A3, OQ3). It now
   carries 10 rows plus a Pricing section stating the two-tier split is "a placeholder, not a
   decision" and to **"keep it off the site."** R15 makes that file the trace target for every
   public claim, so A3 ("ship the two-tier pricing as shown") is now overridden by the document it
   defers to. I ship the `#pricing` section required by R1 with **no price, no Pro column, no
   trial button** — free while in early access, the download CTA, and one line saying paid tiers
   are not decided. Reverting to the mock's two columns is a copy-only change if OQ1 comes back
   "the price is real". This is the one item that wants a human ruling; flagged in the report.
3. **`OVERVIEW.md` is authored** (OQ3 resolved). Hero and how-it-works copy grounds in its
   "Positioning in one line" and the three problem seams, not invention.

## Files

**Add**
- `apps/web/lib/site.ts` — `import 'server-only'`; download URL + support address from env, one
  constant each (R20, R4, BP §13). Values reach the client component as props, never by import.
- `apps/web/components/download-button.tsx` — the only `'use client'` file; wraps an `<a>` and
  calls `track('cta_click', { section })` (R21, R7).
- `apps/web/components/site-header.tsx`, `site-footer.tsx` — Server Components (R1, R2, R5).
- `apps/web/components/marks.tsx` — Server Component; the three inline gauze SVGs from the mocks,
  `currentColor` + a token colour, unique `<pattern>` ids per mark (R12).
- `apps/web/scripts/check-no-literal-colors.mjs` — greps `app/**` + `components/**` for
  `#rgb|#rrggbb|rgb(|hsl(`; wired into the `lint` script so AC6 runs inside the gate.
- `apps/web/e2e/{marketing,responsive,a11y,theme}.spec.ts`, `e2e/perf.spec.ts` (opt-in).

**Change**
- `packages/design-tokens/src/tokens.mjs` — DESIGN.md palette, type stack, radii, plus a
  `darkOverrides` export (R8). Comment block records the measured contrast ratios.
- `packages/design-tokens/build.mjs` — **the generator cannot currently emit dark.** Extend it to
  write `:root{…}`, then `@media (prefers-color-scheme: dark){:root:not([data-theme="light"]){…}}`,
  then `:root[data-theme="dark"]{…}` (R10). `--check` keeps working; naming stays `--<group>-<name>`
  so tokens land as `--color-paper`, `--color-lamp` (CLAUDE.md's `var(--color-*)` rule wins over
  DESIGN.md's bare names; AC10 asserts values, not names).
- `apps/web/app/globals.css` — imports the generated `tokens.css`, reset, base type, and the
  semantic classes for nav/hero/panels/plans/footer/buttons. **One stylesheet, not CSS Modules**:
  one file to audit for literal colour, and it mirrors `_scrim.css`, DESIGN.md's shipped form.
- `apps/web/app/page.tsx` — hero → how-it-works → pricing, all Server Components (R1, R7).
- `apps/web/app/layout.tsx` — header + footer + `<main>`, metadata (title, description, canonical,
  OG), `<Analytics />` stays.
- `apps/web/app/privacy/page.tsx`, `terms/page.tsx` — restyled onto the shared layout; **content
  untouched** (R6).
- `apps/web/package.json` — add `@scrim/design-tokens: workspace:*`, `@axe-core/playwright`;
  `lint` gains the colour check.
- `apps/web/.env.example` — `NEXT_PUBLIC_DOWNLOAD_URL`, `NEXT_PUBLIC_SUPPORT_EMAIL`.
- `docs/MARKETING-FEATURES.md` — rows for every claim the page makes (R15); no pricing row.
- `apps/web/e2e/smoke.spec.ts` — its `heading Scrim` assertion breaks once the `<h1>` becomes the
  hero headline; retarget it.

## Order

1. `pnpm install` in the worktree (no `node_modules` here; BP §23 — real install, never a symlink).
2. Tokens: `tokens.mjs` + `build.mjs` + regenerate; `pnpm --filter @scrim/design-tokens check`.
3. `globals.css` + layout + header/footer/marks; privacy and terms adopt the layout.
4. `page.tsx` sections, then `download-button.tsx` + `lib/site.ts`.
5. Copy pass against MARKETING-FEATURES.md/OVERVIEW.md; add the rows.
6. Tests, then the gate.

## Copy decisions the evidence forces

- **R17:** SCR-0015 is wave 5, unstarted (ORCHESTRATOR.md) — "**never removed to save space**" is
  cut from panel 3. What remains is the kept-offline framing, which SYNTHESIS.md supports.
- **R16:** the Pro export bullet is gone with the Pro column; the Docs claim becomes "Google Docs
  open where they're edited" — export named as a separate read-only copy capped at 10 MB only if
  it appears at all. Never as offline editing (DESIGN.md).
- **R19:** compat reads "macOS 14 or later · Apple silicon and Intel". **The mock's `8.4 MB` is
  dropped** — no artifact exists, so no size is verifiable.
- **R3:** "Sign in" removed from the nav. **R4:** Support is a `mailto:` `<a>` when the env var is
  set and is **not rendered at all when unset** — a dead mailto is the failure R20 exists to avoid.
- Headings stay claims (R18); no copy asserts anything about our sync engine (DESIGN.md, Writing).

## Test strategy

| AC | How |
|---|---|
| 1, 3 | `marketing.spec.ts` — status 200, hero headline, three panel headings, plan name, footer→/privacy,/terms |
| 2 | `responsive.spec.ts` — 390×844 and 1440×900 × 3 routes, `scrollWidth <= innerWidth` |
| 4 | assert the CTA `href` matches `^https://`, is not `#`, and hero === pricing |
| 5 | stub `window.va` via `addInitScript` before load, click, assert one `cta_click` with a section |
| 6 | `check-no-literal-colors.mjs`, run inside `pnpm lint` |
| 7 | `pnpm --filter @scrim/design-tokens check` |
| 8, 9 | `a11y.spec.ts` — `@axe-core/playwright`, 3 routes × `data-theme` light and dark. Fallback if the dep will not install: a computed-style contrast walk (the spec permits it) |
| 10 | `theme.spec.ts` — `colorScheme: 'dark'` unset vs `data-theme="light"`, compare `body` computed `backgroundColor` |
| 12, 13 | network log has no font-host request; with `reducedMotion: 'reduce'`, `getAnimations()` is empty |

## Boundaries I cannot verify, and why

- **AC11 (Lighthouse mobile LCP < 2.5 s)** — no `lighthouse` on PATH and it needs a production
  server. I ship `e2e/perf.spec.ts` measuring LCP via `PerformanceObserver` against
  `next build && next start`, run behind `PERF=1`, and report the number plus the exact Lighthouse
  command. The Lighthouse figure itself is **unverified**.
- **The download artifact (OQ2)** — no signed, notarized DMG and no domain. `NEXT_PUBLIC_DOWNLOAD_URL`
  defaults to `https://github.com/fledgeling-co/scrim/releases/latest`, the documented holding
  target R20 allows. If that repo is private the link 404s for a visitor; **it must be repointed
  before the page is published**, and `.env.example` says so.
- **Support address (OQ4)** — none exists in the repo; env-gated, link omitted when unset.
- **`cta_click` actually reaching Vercel (R21)** — only observable on a Vercel deployment. The test
  proves the call, not the delivery.
- **Privacy/terms content (OQ5)** — the draft describes accounts, sign-in and email while the page
  says no account is needed. Out of scope to rewrite (spec), but it is a Google-verification
  contradiction and I will call it out rather than quietly style over it.
- **Pricing (OQ1)** — see premise 2. Shipped without a price.
