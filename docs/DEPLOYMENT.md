# Scrim — Deployment

Durable deployment knowledge for this repo (the one-time setup steps live in `SETUP-NEXT-STEPS.md`).

## Web (Vercel)

- One Vercel project per deployable; Root Directory = `apps/web`; `vercel.json` pins `regions: ["syd1"]` with a `/api/health` warm cron and turbo-ignore. Set Function CPU to **Performance** in the dashboard (not expressible in vercel.json).
- Promote to prod via merge to main — never the Vercel UI (BP §16).
- Deploys require git author `luke@rhodes.gg`; the Vercel CLI reports the BLOCKED state as **UNKNOWN** — check the dashboard when a deploy stalls.
- Cold-start trap (BP §16): cache the connection/app **promise** across invocations; a bootstrap that exceeds `maxDuration` 504s every cold request while warm ones work, which reads as "intermittent".

## macOS

- **Direct distribution**: `apps/macos/scripts/sign.sh` (Developer ID, `DEVELOPMENT_TEAM` from env) → `notarize.sh` (notarytool → staple → `stapler validate` → `spctl` assess) → `build-dmg.sh`. `ditto` only — zip/cp break the signing seal.
- **Mac App Store / TestFlight**: `cd apps/macos && bundle exec fastlane beta` with the ASC API key in `fastlane/.env`.
- CI: notarytool keychain profiles can't be exported — pass ASC API-key credentials per invocation.
