# SCR-drive-oauth-keychain — Google sign-in and shared token storage

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P0
**Source:** deep research — `claude-local.md` §5.1, `openai-gpt56.md` §1.11

## What

OAuth 2.0 authorization-code flow with PKCE against a loopback redirect, opened in the system
browser. Refresh token stored in a shared Keychain access group so both the host app and the
File Provider extension can read it, with silent refresh and a repair path when it is revoked.

## Why

Google refuses embedded webviews for installed apps with `disallowed_useragent`, custom URI
schemes are no longer supported, and the OOB flow is gone — loopback is the only remaining route.
`code_challenge_method` **defaults to `plain` when omitted**, so S256 must be set explicitly;
this is a silent downgrade, not an error. The extension is launched on demand by `fileproviderd`
and may run before the user has ever opened the app, so the token needs
`kSecAttrAccessibleAfterFirstUnlock` — `WhenUnlockedThisDeviceOnly` fails intermittently in ways
that present as auth bugs.

## Acceptance sketch

- The authorization URL carries `code_challenge_method=S256` and a 43–128 character verifier.
- Sign-in opens the default browser, never an in-app webview.
- The extension process can read the refresh token with the app never having been launched.
- An expired access token refreshes without user interaction.
- A revoked token surfaces the repair screen rather than a generic failure, and retries stop until repaired.
- The token is never written to logs, the shared database, or diagnostics output.

## Open questions

- Which scopes: narrow per-file, or full Drive (restricted, requiring annual security assessment)?
- Do we ship our own OAuth client id, or require the user to supply one until verification lands?
