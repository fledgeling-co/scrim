# Scrim

Mount Google Drive natively into macOS Finder — dataless files, real progress, and offline pinning that survives a reboot.

pnpm + Turborepo monorepo, scaffolded by slipway on 2026-08-14. Read `SETUP-NEXT-STEPS.md` first (hosts + Caddy + accounts), then:

```bash
pnpm install
pnpm dev          # all dev servers
pnpm gate         # lint + typecheck + build (the pre-push gate runs this)
```

Local origin: http://scrim.local (shared machine Caddy — see `Caddyfile`).

## What's here

- **apps/web** — Next.js app → `http://scrim.local` (port 3150). Deploys to Vercel.
- **apps/macos** — SwiftUI macOS app (app.scrim.mac). `cd apps/macos && ./scripts/build.sh` for an unsigned debug build; `sign.sh` → `notarize.sh` → `build-dmg.sh` for release.
- **packages/design-tokens** — token single-source; `tokens.css` is generated, drift-gated by `pnpm gate`.
