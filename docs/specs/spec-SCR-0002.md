# spec-SCR-0002 — Google sign-in and shared token storage

**Status:** Ready for Plan (two owner decisions parked — see Open questions)
**Brief:** `docs/features-to-triage/consumed/SCR-drive-oauth-keychain.md`
**Mocks:** `design/mocks/html/onboarding-connect.html` (matched), `auth-repair.html`, `menubar-signed-out.html`
**Depends on:** none. **Depended on by:** SCR-0004 (domain lifecycle), SCR-0005, SCR-0007.

## Summary

One Google account is connected by an OAuth 2.0 authorization-code + PKCE flow handed off to the
user's default browser and returned over a loopback redirect. The refresh token, access token and
expiry live in a shared Keychain access group readable by both the host app and the File Provider
extension, with silent refresh, a single-writer refresh lock across the two processes, and a
terminal-vs-transient failure split that drives the repair screen. This feature delivers the
credential layer and its two auth screens; it does not create an `NSFileProviderDomain` and makes no
Drive API call beyond the token endpoints.

## Context & evidence

- **Loopback is the only route** (`claude-local.md` §5.1). Installed apps "must open the system
  browser and supply a local redirect URI"; "Custom URI schemes are no longer supported due to the
  risk of app impersonation"; OOB is "no longer supported" and surfaces as `redirect_uri_mismatch`.
  Google prefers `http://127.0.0.1:port` over `localhost`, which "may cause issues with client
  firewalls". Embedded webviews return `disallowed_useragent` (`openai-gpt56.md` §1.11).
- **PKCE downgrades silently** (`claude-local.md` §5.1). `code_challenge_method` "defaults to
  `plain` if omitted"; the verifier is a "high-entropy cryptographic random string" of 43–128
  characters; S256 is "the Base64URL (with no padding) encoded SHA256 hash of the code verifier".
  PKCE is *Recommended*, not required — nothing errors when it is wrong. The client secret is
  "Optional" and installed apps "cannot keep secrets".
- **Refresh tokens are finite** (`claude-local.md` §5.1). "Always returned for installed
  applications", valid until revoked, with per-client/per-user issuance limits — exceeding them means
  "older refresh tokens will stop working". Re-running authorization on every transient failure is
  itself a failure mode.
- **Accessibility class is load-bearing** (`claude-local.md` §5.1, `SYNTHESIS.md` § Facts to design
  against). Use `kSecAttrAccessibleAfterFirstUnlock`, because `fileproviderd` can launch the
  extension before the user has interacted with the app; `WhenUnlockedThisDeviceOnly` "will fail
  intermittently in ways that look like auth bugs".
- **The sharing mechanism** (`claude-local.md` §6.1, `openai-gpt56.md` §1.2). App Groups "allow
  multiple apps produced by a single development team to access shared containers and keychain
  access groups"; `keychain-access-groups` is required on both targets alongside App Sandbox and
  `network.client`.
- **Auth failure is terminal to the framework** (`claude-local.md` §1). `notAuthenticated` /
  `serverUnreachable` "produce a user alert and stop retrying until re-triggered"; "any other
  errors" are transient and auto-retried. Hence `auth-repair.html`: "this screen is not a
  notification — it is the only thing that restarts sync". Retries must genuinely stop.
- **Scope class is a commercial decision** (`openai-gpt56.md` §1.11 and § Knowledge Gaps).
  Restricted scopes require Google verification and an annual third-party security assessment; the
  required scope set is recorded there as `<MISSING_DATA>`.
- **Design and repo constraints.** `DESIGN.md`: lamp accent reserved for the primary action, copy
  names the fix and never blames the user, buttons state the outcome. `onboarding-connect.html`
  treats the hand-off as a security feature rather than apologising for a redirect. Testable logic
  lives in the SPM `AppCore` library (`apps/macos/Package.swift`, `docs/TESTING.md`), and
  `docs/CODING_PRACTICES.md` §4 (A09) bars logging tokens or `Authorization` headers, and OAuth
  codes in query strings.

## Requirements

**Authorization flow**

1. `AppCore` exposes an `OAuthClientConfig` carrying client id, redirect host `127.0.0.1`, token
   endpoint, revocation endpoint and the scope set. No client secret is stored, sent or accepted.
2. The client id is read at launch from a build-time value (Info.plist `SCRIMGoogleClientID`,
   injected via `project.yml`). An absent or placeholder value fails sign-in with a distinct
   `.notConfigured` error carrying a named remedy, never a generic failure.
3. A PKCE verifier is generated per attempt from a CSPRNG, 43–128 characters from the unreserved
   set; the challenge is the base64url-no-padding SHA-256 of it.
4. The authorization URL always carries `code_challenge_method=S256`, `code_challenge`,
   `response_type=code`, `client_id`, `redirect_uri`, `scope`, `access_type=offline` and a
   per-attempt CSPRNG `state`, and is built in one place with no path that can omit the method.
5. The loopback listener binds `127.0.0.1` on an OS-assigned ephemeral port, accepts exactly one
   request, responds with a self-contained page telling the user to return to Scrim, then closes.
   `localhost` is never used as the redirect host.
6. The redirect is rejected unless `state` matches the attempt's value byte-for-byte; a mismatch
   aborts the attempt without exchanging the code.
7. Sign-in opens in the default browser via `NSWorkspace.open`. No `WKWebView`,
   `ASWebAuthenticationSession` or in-app web view participates in authorization.
8. An attempt receiving no redirect within 300 s, or whose listener is cancelled, ends `.cancelled`
   and releases the port; a retry starts a fresh verifier, state and port.
9. The code is exchanged over POST body parameters only — code, verifier and tokens never appear in
   a URL query string (CP §4, Cross-cutting).

**Token storage**

10. Credentials are one Keychain generic-password item per account, keyed by the Google account
    identifier, holding refresh token, access token and access-token expiry.
11. The item is written with `kSecAttrAccessible = kSecAttrAccessibleAfterFirstUnlock`,
    `kSecAttrAccessGroup` set to the shared access group, and `kSecUseDataProtectionKeychain = true`
    on every add, update, query and delete so access-group and accessibility semantics apply.
12. `keychain-access-groups`, `com.apple.security.application-groups`, `app-sandbox` and
    `network.client` are present on the app target and the future FP extension target;
    `com.apple.security.network.server` is present on the app target, which is what permits the
    sandboxed loopback listener to bind.
13. Keychain access sits behind a `CredentialStore` protocol in `AppCore` with an in-memory test
    double, so every rule above is assertable without signing or a live Keychain.
14. Any component may call `CredentialStore.load(account:)` in a cold process with no prior sign-in
    in that process and no shared in-memory state.
15. A `nil` read is distinguished from an OSStatus failure; the latter is surfaced, never silently
    treated as "signed out".
16. Non-secret account facts (id, email, display name, connection state, last error class) go to the
    SCR-0001 shared store behind an `AccountRecordStore` protocol. No token material is written there.

**Refresh and repair**

17. An access token is refreshed when missing, expired, or within 300 s of expiry; a valid cached
    token is reused.
18. Refresh is serialised across processes by an advisory lock on a file in the App Group container.
    A process that cannot take the lock waits for the holder and re-reads the store rather than
    issuing its own refresh, so concurrent host and extension use cannot burn issuance limits.
19. Refresh writes the new access token and expiry back to the Keychain item, preserving the
    existing refresh token when the response omits one.
20. Token-endpoint failures classify into exactly two classes: **terminal** (HTTP 400/401 with
    `invalid_grant`, `invalid_client`, `unauthorized_client`) and **transient** (network failure,
    timeout, 429, 5xx). Anything unrecognised is transient.
21. Transient failures retry with truncated exponential backoff and full jitter capped at 64 s, and
    never move the account to a signed-out state.
22. A terminal failure sets `needsReauthorization`, stops all refresh attempts for that account
    until a repair completes, and is published to both processes by a Darwin notification plus the
    account record.
23. While `needsReauthorization`, the extension's Drive-facing calls return
    `NSFileProviderError.notAuthenticated`, matching the framework's documented alert-and-stop
    behaviour (`claude-local.md` §1).
24. A successful repair reuses the same account identifier, replaces the credential item in place,
    clears `needsReauthorization`, and re-triggers the framework via `NSFileProviderManager`
    (`signalErrorResolved` / `signalEnumerator`) so sync resumes without a restart.
25. Sign-out POSTs the refresh token to Google's revocation endpoint, then deletes the Keychain item
    and clears the account record, in that order. A failed revocation still deletes the local
    credential and is recorded; it never blocks sign-out.

**Surfaces**

26. The hand-off screen implements `onboarding-connect.html`: a `waiting for the browser` state with
    "Open the page again" and "Cancel", and a failure state reading "Sign-in didn't complete — The
    browser closed before Google sent us back. Nothing was changed — try again." Copy comes from the
    mock, not a rewrite.
27. The repair screen implements `auth-repair.html`: names the account, says when the connection
    ended, states what is preserved locally, and offers "Sign in" as the primary action. Revocation
    is never presented as an application fault (`DESIGN.md` § Writing).
28. Both screens use the lamp accent on the primary action only, native SF type, and mono for state
    and timing values (`DESIGN.md` § Palette, § Type). Static first; motion only under
    `prefers-reduced-motion: no-preference`.
29. Connected-account state, `needsReauthorization` and last error class are published as observable
    state for SCR-0008 to render; this feature does not draw the menu bar.

**Secrecy**

30. Refresh tokens, access tokens, authorization codes, PKCE verifiers and `Authorization` headers
    are never written to `os_log`, the shared store, the diagnostics bundle or any error message
    (CP §4, A09). Redaction happens at the logging boundary, not per call site.
31. Secret-bearing types carry an explicit redacting `CustomStringConvertible`; no synthesised
    description exposes a token field.

## Acceptance criteria

Unit-testable in `AppCoreTests` (`cd apps/macos && swift test`, no Keychain, network or signing):

- A1. Every authorization URL produced by the builder contains `code_challenge_method=S256` — the
  test enumerates all builder entry points, so a second code path added later still fails it.
- A2. Verifiers are 43–128 chars from `[A-Za-z0-9-._~]`; 1,000 generations produce no duplicate.
- A3. The challenge equals base64url-no-padding SHA-256 of the verifier for a fixed known vector.
- A4. The redirect URI matches `^http://127\.0\.0\.1:\d+/`; no produced URL contains `localhost`.
- A5. A callback whose `state` differs by one character is rejected, and the stub HTTP client records
  zero token requests.
- A6. The credential write's captured attribute dictionary has
  `kSecAttrAccessible == kSecAttrAccessibleAfterFirstUnlock`, `kSecAttrAccessGroup == <shared group>`
  and `kSecUseDataProtectionKeychain == true`.
- A7. A fresh `CredentialStore` instance with no prior sign-in in that process returns the persisted
  refresh token — the "extension reads it cold" contract at unit level.
- A8. An access token expiring in 299 s triggers a refresh; at 301 s the cached token is returned and
  the stub client records zero requests.
- A9. A 400 `{"error":"invalid_grant"}` sets `needsReauthorization`, and a subsequent refresh call
  issues zero HTTP requests until a repair completes.
- A10. A 503 then a 200 succeeds without changing account state; recorded delays are non-decreasing
  and never exceed 64 s.
- A11. Two concurrent refresh callers against one account produce exactly one token request.
- A12. Sign-out issues a revocation request and deletes the credential item; with revocation stubbed
  to fail, the item is still deleted.
- A13. A full sign-in, refresh and failure sequence driven through a capturing logger contains the
  fixture refresh token, access token, code and verifier zero times.

Verified on device, recorded in the plan's manual checklist:

- A14. With the app never launched after a reboot (unlocked once), a process running under the shared
  access group reads the refresh token successfully.
- A15. Sign-in opens the default browser; no in-app web content process appears, and Google never
  returns `disallowed_useragent`.

## Out of scope

Creating, removing or configuring `NSFileProviderDomain` (SCR-0004). Any Drive API call other than
token exchange, refresh and revocation. The shared SQLite schema and its WAL/locking decisions
(SCR-0001) — consumed here behind `AccountRecordStore`. Multi-account switching UI
(`menubar-accounts.html`, SCR-0008) and account removal with `preserveDirtyUserData`
(`settings-accounts-remove.html`, SCR-0004). `onboarding-welcome.html`, `onboarding-first-sync.html`.
Google OAuth verification and the CASA assessment as a process. Any server-side component — there is
none in this flow.

## Assumptions

1. The scope constant defaults to `https://www.googleapis.com/auth/drive`, because a Finder mount of
   an existing Drive must enumerate files the app did not create, which per-file scope does not
   grant. Inference, not a cited fact; it is Q1, and the scope set is one constant so changing it is
   a one-line change plus a copy change.
2. One account end to end; storage is keyed by account identifier so multi-account is additive.
3. `AppCore` gains `Auth/` (pure logic, protocol-shaped I/O); `AppMain` gains only SwiftUI views. No
   new dependency — `CryptoKit`, `Security` and `URLSession` cover it.
4. App Group `group.app.scrim.mac`, Keychain access group `$(AppIdentifierPrefix)group.app.scrim.mac`,
   both added to `Signing/App.entitlements` and `project.yml`; the real Team ID stays out of the repo
   per `CLAUDE.md`.
5. `onboarding-scopes.html` renders from the same scope constant and is built by whichever feature
   owns the onboarding sequence; this feature only guarantees one source for request and copy.
6. The 300 s authorization timeout and 300 s refresh skew are chosen defaults, not sourced values.

## Open questions

1. **Scope set** — narrow per-file, or full `drive`? Full Drive is restricted and forces an annual
   third-party security assessment on us (`openai-gpt56.md` §1.11). Recommendation: build against
   full `drive`, since the product cannot enumerate an existing Drive without it, and treat the
   assessment as a launch-gate cost with its own decision. Owner call; the build is not blocked.
2. **OAuth client id** — ship our own, or require a user-supplied one until verification lands?
   Recommendation: ship our own, with R2's `.notConfigured` path making an unset id a named,
   self-explaining state so an unverified build stays usable by testers. Owner call; not blocking.
3. Does an unverified/testing-status client shorten refresh-token lifetime enough to make repair a
   routine beta occurrence? Not established anywhere in `docs/deep-research/`; measure in the first
   beta rather than designing for it now.

## Risks

- **Silent PKCE downgrade.** Omitting `code_challenge_method` yields `plain` with no error
  (`claude-local.md` §5.1). A1 asserts over every builder entry point, which is the only shape of
  check that catches a second code path added later.
- **Wrong Keychain accessibility class.** `WhenUnlockedThisDeviceOnly` fails intermittently and
  presents as an auth bug (`claude-local.md` §5.1). A6 asserts the attribute, not the behaviour.
- **Sandbox blocks the loopback listener.** Binding a listening socket under App Sandbox needs
  `com.apple.security.network.server` (R12). This is an inference from the sandbox model, not a cited
  source, and if wrong in either direction it fails only in a signed build, never in `swift test` —
  verify on the first signed build rather than at merge.
- **Refresh-token issuance limits.** Concurrent or looping re-authorization invalidates older refresh
  tokens for the same client/user pair (`claude-local.md` §5.1), presenting as random sign-outs
  across a test fleet. R18 and R21–R22 mitigate.
- **Restricted-scope verification is a launch gate, not a build gate.** If Q1 lands on full `drive`,
  distribution timing depends on an external assessment we do not control.
- **Data-protection Keychain drift.** A credential written without `kSecUseDataProtectionKeychain`
  lands in the file-based keychain, where the access group does not apply and the extension cannot
  read it. R11 makes the flag unconditional; the residual risk is a future call site that omits it.
