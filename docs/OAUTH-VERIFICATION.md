# Google OAuth: what the restricted scope actually costs

**Decided 2026-08-15.** Scrim keeps the restricted `https://www.googleapis.com/auth/drive` scope,
because the product cannot be built without it, and runs unverified for now because it is a personal
app. This file records what that means and what verification would take, so the decision does not
have to be re-derived later.

## Why the scope is not a choice

`drive.file` — the narrow alternative — grants access only to files the app itself created or that
the user picked through Google's own file picker. Scrim mounts an entire Drive into Finder and
enumerates it. There is no picker in that flow and nothing pre-existing was created by us, so
`drive.file` cannot back the product as specified. The choice is the restricted scope or a different
product.

`OAuthClientConfig.defaultScopes` has requested `auth/drive` since SCR-0002. The "start narrow"
recommendation that sat in `ORCHESTRATOR.md` until 2026-08-15 was never applied and could not have
been.

## The project as it actually stands

Configured in the Google Cloud console on 2026-08-15, project **Mac Scrim** (`mac-scrim`, number
`985152652071`, owner `rhodesy22@gmail.com`):

| Thing | Value |
|---|---|
| Drive API | enabled (verified with `gcloud services list --enabled --project=mac-scrim`) |
| Publishing status | Testing |
| User type | External |
| Test users | `rhodesy22@gmail.com` — 1 of the 100 cap |
| Scopes saved | `.../auth/drive` (restricted), `openid`, `.../auth/userinfo.email` |
| OAuth client | **Scrim macOS**, type Desktop app — `985152652071-s5la1qhesap0n2vf31iurrb3nc7d5345.apps.googleusercontent.com` |

The client type is load-bearing and was got wrong once: a Web application client cannot run the
loopback + PKCE flow without a client secret an installed app has no way to keep. The downloaded JSON
for the client above reads `"type": "installed"`, which is the shape `OAuthClientConfig` assumes. The
mis-typed web client is still in the project and is used by nothing.

The client ID reaches the build through `SCRIM_GOOGLE_CLIENT_ID` in the environment →
`apps/macos/project.yml` → `SCRIMGoogleClientID` in both Info.plists. `SETUP-NEXT-STEPS.md` §3 has
the export line.

## Running unverified, which is where this is now

Google lists **personal use** and **development/testing** as explicit exceptions requiring no review
submission. Keep the OAuth consent screen's Publishing Status at **Testing** with an explicit
test-user list, and no verification, no brand review and no security assessment applies.

Three costs come with that, and the third is the one that matters:

- Testers see an **unverified app** warning screen on first consent.
- A cap applies to how many accounts may grant access.
- **The refresh token expires after 7 days.** Google's OAuth documentation states a Testing-status
  project "is issued a refresh token expiring in 7 days, unless the only OAuth scopes requested are
  a subset of name, email address, and user profile". `auth/drive` is not in that subset, so the
  exemption does not apply here.

The 7-day expiry is a real product constraint rather than an inconvenience, because Scrim is
designed to keep syncing with the app quit. In practice: sign-in survives about a week, then the
refresh fails terminally, the extension latches the account `needsReauthorization` (SCR-0002 R22),
the menu bar says so, and sync stops until a person signs in again. That path is built and tested;
it is simply going to be exercised weekly rather than rarely.

## What verification would take, if the weekly re-auth becomes intolerable

From Google's restricted-scope verification page:

1. **Brand verification first.** A publicly reachable home page relevant to the app, a privacy
   policy hosted on the same domain and linked from the consent screen, and domain ownership proven
   through Google Search Console from an Owner/Editor account. Automated review runs in minutes;
   the result is valid for 7 days, and a branding change takes 2–3 business days to re-clear.
2. **Data access request** in the OAuth Verification Center: every scope declared, up to three
   documentation links, the application type, and a written justification for why narrower scopes
   are insufficient. The justification above is that argument.
3. **An unlisted YouTube demo video** showing the English-language consent flow, the correct app
   name on the consent screen, the client ID visible in the address bar, and each scope's
   functionality.

Expect **several weeks** end to end.

## The security assessment probably does not apply, and that is worth checking before budgeting

CASA — the annual third-party assessment run through the App Defense Alliance — is required for an
app requesting restricted data that "has the ability to access data from or through a third-party
server."

**Scrim has no server.** The extension talks to Google directly; nothing is proxied, and the
marketing claim "your files never touch our servers" is true because there are none to touch. On the
wording above, the assessment requirement does not attach. That is a material difference in cost and
it is the thing to confirm with Google rather than assume, because `ORCHESTRATOR.md` carried "forces
an annual third-party security assessment on us" as settled fact for a week and it may simply be
wrong for this architecture.

Confirm it in the verification request rather than budgeting for an assessment nobody has said is
required.

## What is gated in the app meanwhile

`VerificationState` (`AppCore/Auth/VerificationState.swift`) carries whether this build runs against
an unverified project. It is not a kill switch for features — everything works under Testing status —
but it is what lets a surface tell the truth about the weekly expiry instead of presenting a terminal
auth failure as though something had gone wrong.
