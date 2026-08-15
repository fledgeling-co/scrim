# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Operating rules — load before writing code

Two operating specs govern all code in this repo. Read them before generating code and apply them **as you write** — they are the rules the `code-review` skill blocks on:

- **`docs/CODING_PRACTICES.md`** (cited as **CP §n**) — TypeScript boundary safety, NestJS, Next.js App Router + React 19, OWASP-aligned security, cross-cutting logic-bug patterns. Before reporting any change done, run the **CP §7 agent self-review** over your diff and state which files you covered.
- **`docs/NEW_PROJECT_BEST_PRACTICES.md`** (cited as **BP §n**) — stack defaults and day-one decisions. When a task is underspecified, take the BP default instead of inventing one; when you deliberately diverge, say so and why.

**Behaviour under ambiguity** (bias toward caution over speed; for trivial tasks, use judgment):

- **Think before acting.** State assumptions explicitly; if multiple interpretations exist, present them — don't pick silently.
- **Simplicity first.** Minimum change that solves the problem. No speculative features or abstractions.
- **Surgical changes.** Don't "improve" adjacent code; match existing style; mention unrelated problems instead of fixing them. Every changed line traces to the request.
- **Goal-driven execution.** Turn the task into verifiable success criteria before starting and loop until verified.

## Project overview

Mount Google Drive natively into macOS Finder — dataless files, real progress, and offline pinning that survives a reboot. Scaffolded by slipway on 2026-08-14 as a pnpm-workspaces + Turborepo monorepo (BP §17). Local host: `http://scrim.local` via the shared machine Caddy (BP §20); repo `Caddyfile` carries the routes.

## Commands

```bash
pnpm dev              # turbo run dev — every app's dev server
pnpm gate             # lint + typecheck + build + test — run before claiming done
pnpm format           # prettier --write
```

The quality gate is the **husky pre-push hook** (`.husky/pre-push`) running `pnpm turbo run lint typecheck build test`; bypass only with `SKIP_GATE=1 git push`. There is intentionally no hosted CI (BP §19).

## Feature pipeline

**Every new feature request lands in `docs/features-to-triage/` FIRST** — write a brief (copy `docs/features-to-triage/BRIEF-TEMPLATE.md`, add an index row to its README), then run `ship-feature` (one brief) or `ship-fleet` (the backlog) on it. Never build a feature straight from chat: the brief is what makes work reviewable, resumable, and visible to the orchestrators. Triaged specs land in `docs/specs/spec-<ID>.md`, plans in `docs/plans/plan-<ID>.md`, refined HTML mocks in `design/mocks/html/` (ledger: `docs/features-to-triage/LEDGER.md` — IDs are allocated at triage, never self-allocated). Deep research lives in `docs/deep-research/` and is the grounding for briefs, `OVERVIEW.md`, and marketing claims — cite it rather than asserting.

## Documentation map

Durable docs — update the right one **in the same change** that makes it stale: `OVERVIEW.md` (positioning, audience, market context — the source of truth the marketing site and briefs ground in), `docs/MARKETING-FEATURES.md` (feature → benefit → proof rows + pricing; a stale row becomes a false public claim, so update it when a feature ships or changes), `docs/ARCHITECTURE.md` (surfaces, governance, boundary rules), `docs/TESTING.md` (harness map + rules), `docs/DEPLOYMENT.md` (Vercel/fastlane/notarization knowledge), `docs/AI-MODEL-USAGE.md` (every AI feature registers its model tier + call site — the migration index), `docs/deep-research/` (exported research reports; evidence, not assertion), plus the operating specs above.

## Repo layout

- `apps/web/` — Next.js App Router app (port 3150, `http://scrim.local`). Server Components by default; every server-side `lib/` file starts with `import 'server-only'` (BP §3). Security headers live in `next.config.ts`; `output: 'standalone'` is on for Docker parity (BP §17). Deploys to Vercel (one project, Root Directory = `apps/web`, `vercel.json` has turbo-ignore). Next.js vendors its full docs at `node_modules/next/dist/docs/` (16.2+) — for Next APIs, those docs are the source of truth over training data. Common-feature deps are pre-wired per the dAIolog baseline: react-hook-form + @hookform/resolvers (Zod-validated forms), @vercel/analytics (mounted in the root layout), @vercel/blob (client-upload pattern, BP §7 — never POST file bytes through a route handler), @ai-sdk/react (useChat/useObject against lib/ai.ts), date-fns.
- `apps/macos/` — native SwiftUI macOS app. `project.yml` (XcodeGen) is the source of truth — the `.xcodeproj` is generated and gitignored; run `xcodegen generate` after editing it. Bundle id `scrim.fledgeling.app`, plist in `Signing/Info-App.plist`, Developer ID signing is Manual with `DEVELOPMENT_TEAM` injected from the environment — never commit a real Team ID (see `apps/macos/scripts/` for build → sign → notarize → dmg). Two embedded app extensions: `ScrimFileProvider` (`scrim.fledgeling.app.fileprovider`) is what makes a Finder location mountable at all, and `ScrimFileProviderUI` (`scrim.fledgeling.app.fileproviderui`) receives every context-menu action that presents UI — the declaring target *is* the receiver, so which bundle an action is declared in decides which process can ever run it. Both have their sources as an SPM target **and** an Xcode target so `swift build` compiles them. Entitlements are split per configuration across all three bundles: the Release files carry no `com.apple.developer.fileprovider.testing-mode` and the `-Debug` files are the only place it appears — Apple requires it removed before submission, and a test parses the committed files rather than trusting a build setting.
- `packages/design-tokens/` — single source of design tokens (BP §22). `src/tokens.mjs` → generated `tokens.css`; `pnpm --filter @scrim/design-tokens check` fails on drift. Never hand-edit `tokens.css`; components reference `var(--color-*)`, never literal hex.

## Secrets — 1Password

Secrets come from 1Password, never from chat or hardcoding. `apps/web/.env.local` carries `OP_ACCOUNT` (the default 1Password account/team id) and `OP_VAULT` (this project's vault); keys graduate to `op://<vault>/<item>/<field>` references and `scripts/env-pull.sh` resolves them in place with the `op` CLI — values flow 1Password → file directly and never pass through an agent's context. When a new secret is needed, add the empty key to `.env.example` (committed, canonical list — BP §13) and the `op://` reference to `.env.local`.

## External-model egress (the loupe rule)

Calling an external-model CLI (codex, Cursor, any non-Anthropic executor or reviewer) is **data egress**: a read-only sandbox restricts writes, not the network, so the artifact and every file the tool opens leave this machine. The lane is switchable per repo, positionally: it is **OFF** if a whole line in `CLAUDE.md`, `AGENTS.md` or `ORCHESTRATOR.md` begins `OPT-OUT: external-models`. Run `grep -En '^OPT-OUT: external-models' CLAUDE.md AGENTS.md ORCHESTRATOR.md 2>/dev/null` before **every** external call — it is the only kill-switch that reaches a run already in flight. Do not restate the marker anywhere else in a scanned file.

## Portfolio manifest

This project is tracked in `~/Dev/ARMADA.md`, the portfolio manifest the `ship-armada` orchestrator plans from. After completing work here that changes the project's status, features, or the location of its key docs (specs, plans, mocks, ORCHESTRATOR.md), refresh this project's entry with the `armada-sync` skill (fledgeling-plugins).

## Keeping this file honest

`AGENTS.md` is a **symlink** to this file — edit only `CLAUDE.md`, never replace the symlink with a copy. Update this file in the same change as any behaviour/architecture shift; put new depth in `docs/`, not here — this file is loaded into every session, so every line must earn its place.
