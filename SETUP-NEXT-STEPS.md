# Scrim — setup, the manual part

scaffold.sh did everything it can do without sudo or your accounts. What remains:

## 1. Hosts + Caddy (needs sudo — run these yourself)

```bash
sudo sh -c 'printf "127.0.0.1 scrim.local\n127.0.0.1 api.scrim.local\n" >> /etc/hosts'
sed '/^{/,/^}/d' "/Users/lukerhodes/Dev/scrim/Caddyfile" | sudo tee /opt/homebrew/etc/caddy/conf.d/scrim.caddy >/dev/null
sudo caddy reload --config /opt/homebrew/etc/Caddyfile   # or: sudo brew services start caddy
```

## 2. Vercel

```bash
cd /Users/lukerhodes/Dev/scrim/apps/web && vercel link
```

## 3. Release path (TestFlight / App Store / notarized DMG)

Debug/simulator builds need nothing. For release:
- Create an App Store Connect API key (Users & Access → Integrations) and fill `apps/macos/fastlane/.env` (ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_PATH / DEVELOPMENT_TEAM — copy from fastlane/.env.example).
- MAS builds: `cd apps/macos && bundle install && bundle exec fastlane beta`. (The scaffold's `apps/ios` line is gone — there is no iOS app here and never was; `apps/` is `macos` and `web`.)
- Direct mac distribution: `apps/macos/scripts/sign.sh` → `notarize.sh` (one-time: `xcrun notarytool store-credentials notary`) → `build-dmg.sh`.

## Testing

- **macOS (the one that matters):** `cd apps/macos && swift test`. 1,270 tests; the 66 skips are
  device-gated and each names its reason. `pnpm gate` does **not** reach this.
- **Mocks and docs:** `./scripts/visual-gate.sh` — 40 mocks x 2 themes, plus the static tone,
  citation, inventory and link checks.
- Web e2e (Playwright): one-time `pnpm --filter web exec playwright install chromium`, then `pnpm --filter web test:e2e`. Build suites with the acceptance-e2e skill.
- `docs/TESTING.md` is the harness map: what each lane covers and what it deliberately cannot.

## Secrets (1Password)

apps/web/.env.local is seeded with OP_ACCOUNT=rhodes-family.1password.com / OP_VAULT=Dossier. Add op:// references for each secret and run `scripts/env-pull.sh` to resolve them via the op CLI (values go straight to the file).

## Vercel dashboard

vercel.json already pins regions to syd1 with a /api/health warm cron. In the dashboard (Project Settings → Functions), set Function CPU to **Performance** — that tier is not expressible in vercel.json.

## GitHub

The remote is set to git@github.com:fledgeling-co/scrim.git. Create it and push:
```bash
gh repo create fledgeling-co/scrim --private --source "/Users/lukerhodes/Dev/scrim" --push
```

## Finally

- `cd /Users/lukerhodes/Dev/scrim && pnpm dev` then open http://scrim.local
- ~~Bootstrap DESIGN.md before the first UI feature~~ — **done**; `DESIGN.md` is written and 40
  mocks are built (`design/mocks/html/INDEX.md`).
- ~~Add this project to ~/Dev/ARMADA.md~~ — **done**; the entry is there and is refreshed with
  `armada-sync` after status-changing work.
