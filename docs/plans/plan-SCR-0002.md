# plan-SCR-0002 — Google sign-in and shared token storage

**Spec:** `docs/specs/spec-SCR-0002.md` · **Surface:** macos · **Mocks:** `onboarding-connect.html`, `auth-repair.html`

## Shape

All logic lands in the SPM package so `cd apps/macos && swift test` covers it without signing, a
Keychain, or a network. Every OS boundary sits behind a protocol with a double. Two structural
decisions worth stating up front:

1. **New SPM target `AppUI`** (SwiftUI, depends on `AppCore`). `docs/TESTING.md` says AppCore is
   UI-free and AppMain is a thin shell; views written into `Sources/AppMain` are compiled only by
   Xcode, so R26–R28 would ship outside the gate. `AppUI` gets them compiled by `swift build`.
   `docs/TESTING.md` is updated in the same change.
2. **The Keychain attribute dictionary is built by a pure function** and executed through a
   `KeychainPerforming` protocol, so A6 asserts the real dictionary against a capturing double.

## Files

**Add — `Sources/AppCore/Auth/`**

| File | Holds |
|---|---|
| `OAuthClientConfig.swift` | client id, `127.0.0.1`, endpoints, the single scope constant, 300 s timeout/skew, 64 s backoff cap |
| `ClientID.swift` | `.notConfigured` detection (empty / unsubstituted `$(…)` / not `*.apps.googleusercontent.com`) with a named remedy |
| `PKCE.swift` | CSPRNG verifier (43–128, unreserved set), base64url-no-padding SHA-256 challenge (CryptoKit) |
| `AuthorizationURLBuilder.swift` | the **only** URL producer; `code_challenge_method=S256` is unconditional; `allEntryPoints` registry beside it |
| `LoopbackListener.swift` | `LoopbackListening` protocol + `NWListener` impl: `127.0.0.1`, port `.any`, one request, self-contained return-to-Scrim page, close |
| `AuthorizationCallback.swift` | parse redirect; byte-for-byte `state` compare before anything else |
| `HTTPClient.swift` | `HTTPPerforming` protocol, `HTTPRequest/Response`, `URLSessionHTTPClient` |
| `TokenEndpoint.swift` | exchange / refresh / revoke — POST body only, never a query string (CP §4) |
| `TokenFailure.swift` | terminal (`invalid_grant`/`invalid_client`/`unauthorized_client` on 400/401) vs transient; unrecognised ⇒ transient |
| `Backoff.swift` | truncated exponential + full jitter, capped 64 s; `Sleeping` protocol |
| `Secrets.swift` | `RefreshToken`/`AccessToken`/`AuthorizationCode`/`PKCEVerifier` wrappers with redacting `description` + `debugDescription` |
| `CredentialStore.swift` | protocol + `InMemoryCredentialStore`; `nil` read distinct from `OSStatus` failure |
| `KeychainCredentialStore.swift` | `KeychainPerforming` protocol + `SecItem*` impl; pure `KeychainQuery` builder sets `kSecAttrAccessibleAfterFirstUnlock`, `kSecAttrAccessGroup`, `kSecUseDataProtectionKeychain` on **every** add/update/query/delete |
| `AccountRecordStore.swift` | protocol + in-memory double; non-secret facts only (SCR-0001 supplies the concrete store) |
| `RefreshLock.swift` | `RefreshLocking` protocol + `flock()` impl on an App Group file |
| `TokenProvider.swift` | actor: reuse / refresh-at-300 s / lock-then-re-read / write-back preserving refresh token / classify / backoff / `needsReauthorization` latch |
| `AuthCoordinator.swift` | attempt lifecycle (`NSWorkspace.open` behind `BrowserOpening`), 300 s timeout ⇒ `.cancelled`, repair, sign-out ordering |
| `AuthState.swift` | `@Observable` connection state, `needsReauthorization`, last error class (R29) |
| `AuthStateBroadcast.swift` | `AuthStateBroadcasting` protocol + Darwin-notification impl |
| `FileProviderAuthSignal.swift` | pure map to `NSFileProviderErrorDomain` / `notAuthenticated`; `SyncResumeSignalling` protocol + no-op |
| `AuthLog.swift` | the redaction boundary; `LogSink` protocol; only redacted `String`s reach a sink |

**Add — `Sources/AppUI/`:** `AuthPalette.swift` (DESIGN.md tokens; lamp on the primary action only,
mono for state/timing), `ConnectAccountView.swift` (waiting + failure states, copy verbatim from
the mock), `AuthRepairView.swift` (account, when the connection ended, what is preserved, "Sign in"
primary). Static first; motion only under `prefers-reduced-motion: no-preference`
(`accessibilityReduceMotion`).

**Change:** `Package.swift` (add `AppUI` target/product), `project.yml` (depend on `AppUI`; inject
`SCRIM_GOOGLE_CLIENT_ID` from the environment as `DEVELOPMENT_TEAM` already is),
`Signing/Info-App.plist` (`SCRIMGoogleClientID`), `Signing/App.entitlements` (add
`application-groups`, `keychain-access-groups`, `network.server`), `Sources/AppMain/App.swift`
(read the client id from the bundle, own the object graph, present the two views),
`docs/TESTING.md` (AppUI row + the live-listener opt-in).

**Add — `Signing/Extension.entitlements`:** the four entitlements R12 requires on the FP extension,
staged as a file only. Creating the extension target is SCR-0004; a file costs nothing and stops
the requirement being re-derived.

## Order

1. Package/target scaffolding, `Secrets`, `AuthLog` — the redaction boundary exists before anything
   that could log a token.
2. `PKCE` → `AuthorizationURLBuilder` → `AuthorizationCallback` (A1–A5).
3. `KeychainQuery` → `CredentialStore` → `KeychainCredentialStore` (A6, A7).
4. `HTTPClient` → `TokenEndpoint` → `TokenFailure` → `Backoff` → `RefreshLock` → `TokenProvider`
   (A8–A11).
5. `AuthCoordinator` (sign-out ordering, A12), `AuthState`, broadcast, FP signal.
6. `LoopbackListener` real impl.
7. `AppUI` views; `AppMain` wiring; entitlements, plist, project.yml, docs.
8. Full-sequence logging test (A13); gate.

## Tests (`Tests/AppCoreTests/Auth/`)

A1 two ways: the `allEntryPoints` registry asserted for `code_challenge_method=S256`, **plus** a
source-guard test that scans `Sources/AppCore` for `accounts.google.com` or authorization-URL
assembly outside `AuthorizationURLBuilder.swift` and fails on a second code path. A2 1,000
generations, charset + length + uniqueness. A3 fixed RFC 7636 vector. A4 regex over produced
redirect URIs; no `localhost` anywhere in the built URL. A5 one-character `state` mutation ⇒
rejected, stub records zero token requests. A6 captured attribute dictionary from the double,
asserted on all four operations. A7 second `CredentialStore` instance over the same backing double,
no shared in-memory state. A8/A10 injected `DateProviding` + recording `Sleeping` — 299 s refreshes,
301 s does not; delays non-decreasing and ≤64 s. A9 `invalid_grant` latches and the next call issues
zero requests. A11 two concurrent `validAccessToken` calls ⇒ exactly one request. A12 revocation
stubbed to fail still deletes. A13 drives sign-in → refresh → terminal failure through a capturing
sink and asserts each fixture secret appears zero times.

The real `NWListener` gets a live 127.0.0.1 round-trip test gated behind
`SCRIM_LOOPBACK_LIVE_TEST=1` — binding a listening socket can raise a firewall prompt, and a gate
that can hang is worse than one that skips. Default `swift test` skips it.

## Boundaries stubbed, and why

| Boundary | Protocol | Unverified until |
|---|---|---|
| Keychain | `KeychainPerforming` | a signed build with a real team prefix — the access group is meaningless unsigned (A14) |
| Google token endpoints | `HTTPPerforming` | a real Google account and a registered client id |
| Default browser | `BrowserOpening` | a signed build (A15) |
| Sandboxed loopback bind | `LoopbackListening` | a signed build — the spec's own risk note: `network.server` is an inference, and it fails only under the sandbox |
| App Group `flock` | `RefreshLocking` | two real processes; needs the FP extension (SCR-0004) |
| `NSFileProviderManager` resume | `SyncResumeSignalling` | a registered domain (SCR-0004). The `notAuthenticated` mapping itself is pure and is tested |
| Non-secret account facts | `AccountRecordStore` | SCR-0001's SQLite store |
| Darwin notification delivery | `AuthStateBroadcasting` | two real processes |

## Manual checklist (device, after a signed build)

- **A14** reboot, unlock once, never launch Scrim, then read the refresh token from a process under
  the shared access group.
- **A15** sign-in opens the default browser; no in-app web content process; no `disallowed_useragent`.
- Confirm the sandboxed loopback listener binds with `com.apple.security.network.server`.

## Carried decisions

Scope stays the single constant `https://www.googleapis.com/auth/drive` (spec Assumption 1, Q1 —
owner's call, one-line change). Client id ships env-injected with the `.notConfigured` path, which
serves either answer to Q2. The repair screen's "Remove this account…" button renders only when the
host supplies a handler; SCR-0004 owns account removal.
