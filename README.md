# Scrim

Mount Google Drive natively into macOS Finder — dataless files, real progress, and offline pinning that survives a reboot.

pnpm + Turborepo monorepo, scaffolded by slipway on 2026-08-14. Read `SETUP-NEXT-STEPS.md` first (hosts + Caddy + accounts), then:

```bash
pnpm install
pnpm dev          # all dev servers
pnpm gate         # lint + typecheck + build + test (the pre-push gate runs this)
```

Local origin: http://scrim.local (shared machine Caddy — see `Caddyfile`).

Most of this project is Swift, and `pnpm gate` does not reach it. The macOS suite is its own
command, and it is the one that matters:

```bash
cd apps/macos && swift test     # 1,270 tests; 66 are device-gated skips that name their reason
./scripts/visual-gate.sh        # 40 mocks x 2 themes, plus the static mock and docs checks
```

`docs/TESTING.md` is the harness map — what each lane covers, and what it deliberately cannot.

## What's here

- **apps/web** — Next.js app → `http://scrim.local` (port 3150). Deploys to Vercel.
- **apps/macos** — SwiftUI macOS app (scrim.fledgeling.app). `cd apps/macos && ./scripts/build.sh` for an unsigned debug build; `sign.sh` → `notarize.sh` → `build-dmg.sh` for release.
- **packages/design-tokens** — token single-source; `tokens.css` is generated, drift-gated by `pnpm gate`.
