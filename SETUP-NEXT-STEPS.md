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

## 3. Google OAuth — done in the console, needs one env var here

The Cloud project is **Mac Scrim** (`mac-scrim`, project number `985152652071`, owner
`rhodesy22@gmail.com`). Set up on 2026-08-15: Drive API enabled, consent screen branded, restricted
scope `auth/drive` plus `openid` and `userinfo.email` saved under Data access, publishing status
**Testing** / user type **External**, and `rhodesy22@gmail.com` added as the one test user.

The Desktop OAuth client is **Scrim macOS**:

```
985152652071-s5la1qhesap0n2vf31iurrb3nc7d5345.apps.googleusercontent.com
```

That is a public identifier, not a secret — an installed app cannot keep one, which is why the flow
is loopback + PKCE with no client secret (`AppCore/Auth/OAuthClientConfig.swift`). The build reads it
from the environment, so export it before generating or building:

```bash
export SCRIM_GOOGLE_CLIENT_ID=985152652071-s5la1qhesap0n2vf31iurrb3nc7d5345.apps.googleusercontent.com
cd apps/macos && xcodegen generate
```

`project.yml` injects it into both the app and extension targets, and each Info.plist publishes it as
`SCRIMGoogleClientID`. If it is unset, `ClientID` detects the unsubstituted `$(SCRIM_GOOGLE_CLIENT_ID)`
reaching the plist and says so rather than failing obscurely at sign-in.

Two things to expect while the project stays in Testing: the consent screen shows an unverified-app
warning, and **the sign-in lasts about 7 days** before the refresh token expires and the account
latches `needsReauthorization`. That is Google's rule for a Testing project requesting anything
outside name/email/profile, not a bug — `docs/OAUTH-VERIFICATION.md` has the reasoning and what
verification would cost.

There is also a leftover **Web application** client (`985152652071-eg58d7qf...`) in the same project
from a mis-picked type. Nothing uses it; delete it in the console when convenient. Two
`client_secret_*.json` downloads sit in `~/Downloads` and can go — the app needs neither.

## 4. Apple signing — done; the Debug build runs on this Mac

Team **Luke Rhodes — H4HGFL52W7**. Bundle ids moved to the `scrim.fledgeling.app` scheme on
2026-08-15 (from `app.scrim.mac`), matching the other 20 App IDs on the team:

| Target | Bundle id |
|---|---|
| App | `scrim.fledgeling.app` |
| File Provider | `scrim.fledgeling.app.fileprovider` |
| File Provider UI | `scrim.fledgeling.app.fileproviderui` |
| App Group | `group.scrim.fledgeling.app` |

Xcode's automatic signing created the two extension App IDs, the App Group and every capability
itself once an Apple ID was signed in — no portal work was needed in the end. This Mac is registered
as device `92HF89UF9D` (provisioning UDID `00006041-000C49140A80801C`). Note that on Apple silicon
the Provisioning UDID is **not** the Hardware UUID; `system_profiler SPHardwareDataType` prints both
and only the former is what Xcode matches. A device registered under the Hardware UUID
(`3X9ZZV73KN`) is disabled and can be ignored.

`project.yml` still declares `CODE_SIGN_STYLE: Manual`, which is right for the Developer ID release
path. For a local Debug build, override it:

```bash
export SCRIM_GOOGLE_CLIENT_ID=985152652071-s5la1qhesap0n2vf31iurrb3nc7d5345.apps.googleusercontent.com
export DEVELOPMENT_TEAM=H4HGFL52W7
cd apps/macos && xcodegen generate
xcodebuild -project Scrim.xcodeproj -scheme Scrim -configuration Debug \
  CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM=H4HGFL52W7 -allowProvisioningUpdates build
```

The built bundle carries `com.apple.developer.fileprovider.testing-mode`, the app group, the
keychain group and the real client id, and embeds both `.appex` plugins.

## 5. Release path (TestFlight / App Store / notarized DMG)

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
