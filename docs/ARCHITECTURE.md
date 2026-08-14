# Scrim — Architecture & Repo Shape

Mount Google Drive natively into macOS Finder — dataless files, real progress, and offline pinning that survives a reboot. A pnpm + Turborepo monorepo (BP §17). This doc is the durable map of the surfaces and their boundary rules — update it in the same change as any architecture shift.

## Surfaces and governance

| Surface | Path | Stack | Governed by | Ships to |
|---|---|---|---|---|
| Web app | `apps/web` | Next.js App Router, React, TS strict | `docs/CODING_PRACTICES.md` + `docs/NEW_PROJECT_BEST_PRACTICES.md` | Vercel (syd1) |
| macOS app | `apps/macos` | Swift/SwiftUI via XcodeGen (SPM `AppCore` holds logic) | Apple platform conventions + CP cross-cutting rules | Developer ID DMG / TestFlight (fastlane) |
| Design tokens | `packages/design-tokens` | Generated `tokens.css` from one source, drift-gated | BP §22 | consumed by every UI surface |

## Boundary rules (the ones that don't move)

- **The browser calls only its own BFF** — client HTTP goes through `apps/web` route handlers, which attach auth/tenant context server-side; the API is never called from the browser directly (BP §24).
- **The server is the single authority for env- and tenant-gated behaviour** — never branch on `NODE_ENV` or a public env var in client code (BP §24).
- **Trust boundaries are Zod-validated, never cast** — including AI/model output (CP §1, BP §6).
- **Secrets live in 1Password** (`.env.local` op:// references; see CLAUDE.md § Secrets), never in source or chat.
- **Cross-surface logic lives once**: shared business logic belongs in `crates/core` (when present) or a shared package — never duplicated per platform.
