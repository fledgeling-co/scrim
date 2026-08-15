# spec-SCR-0002 — Google sign-in and shared token storage

**Status:** Merged. All three open questions settled 2026-08-15 (see Decisions).
**Brief:** `docs/features-to-triage/consumed/SCR-drive-oauth-keychain.md`
**Mocks:** `design/mocks/html/onboarding-connect.html` (matched), `auth-repair.html`, `menubar-signed-out.html`
**Depends on:** none. **Depended on by:** SCR-0004 (domain lifecycle), SCR-0005, SCR-0007.

**Adversarial review:** 2026-08-15, **out-of-family** (grok-4.6 via the Grok CLI, substituted for
codex `gpt-5.6-sol` which is rate-limited until 2026-08-20) — findings in
`docs/reviews/review-SCR-0002.md`. One finding was rejected (the Context "Scope class" bullet, which
already stated the conditional correctly); the rest are resolved in place or recorded against
SCR-0004 / SCR-0006 / SCR-0007 under Out of scope.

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
- **Auth failure is terminal to the framework** — but only where the source actually says so.
  `claude-local.md` **§2.1**, third of the `fetchContents` contract terms: `notAuthenticated` /
  `serverUnreachable` "produce a user alert and stop retrying until re-triggered", and "The system
  considers any other errors to be transient, and automatically retries." That is a `fetchContents`
  contract, not a documented rule for every Drive-facing call; no source in `docs/deep-research/`
  generalises it, and the extension-side mapping is owned by SCR-0006 (`fetchContents`) and
  SCR-0007 (writes), not here. What this feature takes from it is the shape of the repair loop —
  hence `auth-repair.html`: "this screen is not a notification — it is the only thing that restarts
  sync". Retries must genuinely stop.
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
12. `keychain-access-groups`, `com.apple.security.application-groups`, `app-sandbox`,
    `network.client` and `com.apple.security.network.server` are present on the **app target**; the
    last is what permits the sandboxed loopback listener to bind. The access-group and App Group
    identifiers are defined once (Assumption 4) and are the contract any later access-group process
    must adopt verbatim; carrying them on the File Provider extension target is SCR-0004 clause 19,
    because that spec creates the target. This feature cannot assert an entitlement on a target that
    does not exist yet.
13. Keychain access sits behind a `CredentialStore` protocol in `AppCore`, with an in-memory double
    for callers under test and a spy over the Security API for capturing the attribute and query
    dictionaries of R11. What this makes assertable without signing or a live Keychain is the query
    and attribute contract (A6, A7); cross-process readability is not reachable this way and is
    device-verified (A14).
14. Any component may call `CredentialStore.load(account:)` in a cold process with no prior sign-in
    in that process and no shared in-memory state.
15. A `nil` read is distinguished from an OSStatus failure; the latter is surfaced, never silently
    treated as "signed out".
16. Non-secret account facts (id, email, display name, **`domainIdentifier`**, connection state, last
    error class) go to the SCR-0001 shared store behind an `AccountRecordStore` protocol. No token
    material is written there. `domainIdentifier` is the stable per-account UUID SCR-0004 mints at
    first sign-in and registers its `NSFileProviderDomain` under; it lives here because SCR-0001's
    tables (`items`, `sync_anchors`, `transfers`, `pins`, `conflicts`, `errors`, `commands`) carry no
    account identity, so SCR-0004 clause 2 had nowhere else to put it and its AC1 nothing to assert
    against. **Added 2026-08-15 by SCR-0004's out-of-family review, after this item merged.
    Delivered by SCR-0004's build:** `AccountRecord.domainIdentifier` is a required
    `DomainIdentifier`, minted by `AuthCoordinator` at first sign-in and never re-minted for an
    account that still has a record — which is what makes signing back in reconnect the same
    sidebar entry rather than create a second one.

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
23. `needsReauthorization` is readable by any access-group process from the account record plus the
    R22 Darwin notification, before that process issues a token request, so a consumer can answer
    the system without a network round trip. Mapping that state onto
    `NSFileProviderError.notAuthenticated` belongs to the specs that own the extension entry points
    (SCR-0006 `fetchContents`, SCR-0007 writes) and is not required or asserted here — this feature
    ships no extension.
24. A successful repair reuses the same account identifier, replaces the credential item in place,
    clears `needsReauthorization`, and publishes the cleared state over the same Darwin notification
    and account record as R22, so a domain owner can resume sync without a restart. This feature
    registers no domain and so makes no `NSFileProviderManager` call. **Consuming the cleared state
    (`signalErrorResolved` / `signalEnumerator`) is SCR-0018's (recovery) and SCR-0006's (the
    `notAuthenticated` reporting half), not SCR-0004's.** This sentence previously assigned it to
    SCR-0004, which never accepted it while SCR-0006 clause 18 assigned it to SCR-0018 — so nobody
    owned it, and a domain would have stayed `notAuthenticated` after a successful Sign in until
    something unrelated happened to signal. Corrected 2026-08-15 by SCR-0004's out-of-family review.
25. Sign-out POSTs the refresh token to Google's revocation endpoint, then deletes the Keychain item,
    in that order. A failed revocation still deletes the local credential and is recorded; it never
    blocks sign-out.

    **It does not clear the account record.** SCR-0004 clause 16a owns the row's lifetime and keeps
    it with connection state `signed-out`, because the domain stays registered and browsable
    ("signed out · local files kept" in `settings-accounts.html` and `menubar-accounts.html`).
    Clearing the row while the domain is registered would make it an orphan under SCR-0004 clause 8;
    clearing both would delete the Settings row the mocks require. Deleting the account record is
    what *removal* does (SCR-0004 clauses 12–16), and sign-out is not removal. Corrected 2026-08-15
    by SCR-0004's out-of-family review, after this item merged. **Delivered by SCR-0004's build:**
    `AuthCoordinator.signOut` now marks the record `signedOut` instead of deleting it, and
    `AuthCoordinatorTests` asserts the survivor and its `domainIdentifier`. The divergence between
    shipped code and amended spec is closed.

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
- A7. `load(account:)` on a `KeychainCredentialStore` that has performed no `save` in that instance
  issues exactly one `SecItemCopyMatching` through the injected Security-API spy, and the query
  carries `kSecAttrAccessGroup == <shared group>` and `kSecUseDataProtectionKeychain == true`; a
  second, independently constructed instance issues its own query rather than returning a value
  held in instance or static state. This asserts that nothing but the Keychain can satisfy a read —
  it does **not** assert that a *different process* can read the item, which no in-process test can
  reach, and which A14 covers as far as this feature's process inventory allows.
- A8. An access token expiring in 299 s triggers a refresh; at 301 s the cached token is returned and
  the stub client records zero requests.
- A9. A 400 `{"error":"invalid_grant"}` sets `needsReauthorization`, and a subsequent refresh call
  issues zero HTTP requests until a repair completes.
- A10. A 503 then a 200 succeeds without changing account state. With the jitter source injected,
  attempt *n* samples from `[0, min(64 s, base × 2^n)]`: the recorded sampling **ceilings** are
  non-decreasing and saturate at 64 s, and every recorded delay falls inside its own attempt's
  range. The delays themselves are deliberately not asserted to be non-decreasing — full jitter
  (R21) samples from zero every attempt and legitimately produces a shorter wait after a longer one,
  so a monotone-delay assertion would make R21 and this criterion unsatisfiable together.
- A11. Two concurrent refresh callers in one process against one account produce exactly one token
  request, and the loser obtains the winner's token by re-reading the store rather than by awaiting
  a shared in-memory result.
- A11b. The R18 lock is asserted against a real lock file in an injected container directory with a
  second OS process spawned by the test: while that process holds the lock, the in-test caller
  blocks, then reads the store, and issues zero token requests. An implementation whose
  serialisation is in-process only passes A11 and fails this — which is the whole point of R18.
- A12. Sign-out issues a revocation request and deletes the credential item; with revocation stubbed
  to fail, the item is still deleted.
- A13. A full sign-in, refresh and failure sequence driven through a capturing logger contains the
  fixture refresh token, access token, code and verifier zero times.

Verified on device, recorded in the plan's manual checklist:

- A14. After a reboot and a single login-window unlock, the host app on its first launch reads the
  refresh token and refreshes successfully with no fresh sign-in — the check that
  `kSecAttrAccessibleAfterFirstUnlock` is genuinely in force, run through the one access-group
  process this feature ships. The stronger reading — a *second* access-group process reading the
  item with the app never launched — has no actor until the File Provider extension exists, and is
  recorded against SCR-0004 rather than pretended to here.
- A15. Sign-in opens the default browser; no in-app web content process appears, and Google never
  returns `disallowed_useragent`.

## Out of scope

Creating, removing or configuring `NSFileProviderDomain` (SCR-0004), and with it every
`NSFileProviderManager` call — including the `signalErrorResolved` / `signalEnumerator` that
consumes R24's cleared state. Entitlements on the File Provider extension target (SCR-0004 clause
19), which does not exist until that spec creates it. Mapping `needsReauthorization` onto
`NSFileProviderError.notAuthenticated` at an extension entry point (SCR-0006 for `fetchContents`,
SCR-0007 for writes). Any Drive API call other than token exchange, refresh and revocation. The
shared SQLite schema and its WAL/locking decisions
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
4. App Group `group.scrim.fledgeling.app`, Keychain access group `$(AppIdentifierPrefix)group.scrim.fledgeling.app`,
   both added to `Signing/App.entitlements` and `project.yml`; the real Team ID stays out of the repo
   per `CLAUDE.md`.
5. `onboarding-scopes.html` renders from the same scope constant and is built by whichever feature
   owns the onboarding sequence; this feature only guarantees one source for request and copy.
6. The 300 s authorization timeout and 300 s refresh skew are chosen defaults, not sourced values.

## Decisions (formerly open questions)

Settled 2026-08-15. The third was recorded here as "not established anywhere in
`docs/deep-research/`; measure in the first beta" — it is documented first-party and the answer
changes a shipped surface.

- **Scope set: full `https://www.googleapis.com/auth/drive`.** Narrow per-file scopes
  (`drive.file`) grant access only to files the app created or the user picked in a Google picker,
  which cannot back a Finder mount of an *existing* Drive — the product's entire premise is
  enumerating what is already there. There is no narrower scope that ships this product, so the
  question is not really open; what is open is the *price*. **Cost if wrong:** if `drive` is in the
  restricted class, we owe an annual third-party security assessment, which is a recurring cost that
  lands on whatever this is priced at. That is a launch gate, not a build gate — read the class off
  Google's current scope table before pricing, not before building. Recorded in `OVERVIEW.md`'s
  commercial-research prerequisite.
- **OAuth client id: ship our own.** R2's `.notConfigured` path already makes an unset id a named,
  self-explaining state rather than a generic failure, so an unverified build stays usable by testers
  and a misconfigured one says so. Requiring each user to supply a client id would trade a one-time
  cost we pay for a permanent cost every user pays.
- **Does an unverified/testing-status client shorten refresh-token lifetime enough to make repair a
  routine beta occurrence? Yes — decisively, and it is documented.** Google's OAuth 2.0 page: a
  project whose external consent screen is in **Testing** gets *"a refresh token expiring in 7
  days"*, and the exemption is only for scopes limited to name, email and profile — which ours are
  not. **So every beta tester is signed out weekly by construction.**

  Three consequences, none of which is a code change:
  1. `auth-repair.html` is a **routine weekly surface during beta**, not an exceptional one. Its copy
     must not read as alarming or as though something broke — `DESIGN.md`'s rule that three of the
     four failure classes are normal operation extends to this one for as long as the app is in
     Testing.
  2. The repair loop gets exercised constantly, which is good: R21's terminal-vs-transient split and
     the `needsReauthorization` latch will be under continuous real use rather than tested once.
  3. It is **not** a reason to widen scopes. The exemption requires dropping `drive`, which is the
     product.

  Also from the same page and worth recording against R-refresh-token-limits: a refresh token also
  dies after **six months unused**, on a password change where Gmail scopes are held, and when the
  account exceeds **100 live refresh tokens per client id** (oldest silently invalidated).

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
- **Restricted-scope verification is a launch gate, not a build gate.** If Q1 lands on full `drive`
  *and* that scope is in fact in Google's restricted class — which `docs/deep-research/` does not
  establish either way, see Q1 — distribution timing depends on an external assessment we do not
  control.
- **Data-protection Keychain drift.** A credential written without `kSecUseDataProtectionKeychain`
  lands in the file-based keychain, where the access group does not apply and the extension cannot
  read it. R11 makes the flag unconditional; the residual risk is a future call site that omits it.

## Progress — 2026-08-15

Built in `apps/macos`. Gate: `cd apps/macos && swift build && swift test` exits 0 — 58 tests,
3 skipped, 0 failures.

Delivered under the gate: A1–A13, plus A11b against a real lock file with a second OS process
(`Sources/ScrimLockProbe`). A1 is asserted twice — over the `allEntryPoints` registry and by a
source guard that fails if a second file assembles an authorization URL.

Parked, present and skipped with the reason in the skip message
(`Tests/AppCoreTests/Auth/DeviceLaneTests.swift`):

- **A14, A15** — device-verified. They need a reboot, a signed build with a real
  `$(AppIdentifierPrefix)`, and a real Google account; see the plan's manual checklist.
- **Live loopback round trip** — opt in with `SCRIM_LOOPBACK_LIVE_TEST=1`. Verified passing
  once by hand on 2026-08-15; off by default because binding a listening socket can raise a
  firewall prompt.

Deviation from the plan: `FileProviderAuthSignal.swift` was not written. The plan listed a
pure map onto `NSFileProviderError.notAuthenticated`, and R23 and Out of scope both place that
mapping with SCR-0006 / SCR-0007. R23's own requirement — that `needsReauthorization` is
readable from the account record before a token request — is delivered and asserted (A9).
