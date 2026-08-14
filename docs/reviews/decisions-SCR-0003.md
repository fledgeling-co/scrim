# Decisions — SCR-0003 open questions

**Date:** 2026-08-15
**What this is:** a decision pass over every Open question in
`docs/specs/spec-SCR-0003.md`. Not a review. Adversarial findings for this spec
were already applied; this file only settles what that pass left open.
**This file only.** The spec itself is not edited here.
**Constraint:** decide every question. Do not defer to a human. Do not leave a
decision hanging on an experiment nobody has scheduled. These questions gate
**public copy on a merged marketing page**, so a decision here is a claim on a
live site. "We cannot support this claim yet" is a real answer.

Two patterns used where they fit: a question that resolves to "do not block on
this" is a decision when the measurement cannot change the architecture; a
question that was framed wrongly is answered by saying so and answering the
right one.

No File Provider header is load-bearing for these five questions. The facts that
are, were read from Google's current pages and from the shipped repo.

**First-party sources (not `docs/deep-research/`):**

- Google Drive API, retrieved 2026-08-15:
  - [Choose Google Drive API scopes](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) (updated 2026-07-22)
  - [Download and export files](https://developers.google.com/workspace/drive/api/guides/manage-downloads) (updated 2026-08-10)
- Google Identity / Cloud Help, retrieved 2026-08-15:
  - [OAuth 2.0 Policies](https://developers.google.com/identity/protocols/oauth2/policies) (modified 2026-08-05)
  - [Restricted scope verification](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification) (updated 2026-07-17)
  - [Verification requirements](https://support.google.com/cloud/answer/13464321)
  - [Security Assessment](https://support.google.com/cloud/answer/13465431)
  - [OAuth 2.0 Scopes for Google APIs](https://developers.google.com/identity/protocols/oauth2/scopes) — Google OAuth2 API / OpenID Connect rows
  - [OpenID Connect](https://developers.google.com/identity/protocols/oauth2/openid-connect)
  - [CASA overview](https://appdefensealliance.dev/casa) (updated 2026-06-27)
- Repo, same day: `OVERVIEW.md` § Market context; `docs/MARKETING-FEATURES.md` § Pricing;
  `docs/LAUNCH.md`; `docs/DEPLOYMENT.md`; `docs/ARCHITECTURE.md`;
  `docs/specs/spec-SCR-0002.md` Decisions; `apps/macos/Sources/AppCore/Auth/OAuthClientConfig.swift`;
  `apps/web/lib/site.ts`; `apps/web/app/{page,privacy,terms}/page.tsx`;
  `apps/web/app/api/health/route.ts`; `SETUP-NEXT-STEPS.md`.
- Live checks, 2026-08-15: `https://github.com/fledgeling-co/scrim` and
  `…/releases/latest` both return HTTP 404. No `.dmg` exists under the repo.
  `docs/LAUNCH.md` § Domain is still "availability checked, not purchased".

---

## Already settled and not reopened

**OQ3 is closed.** The spec already marks it answered: `OVERVIEW.md` is authored
and is the grounding this page uses. Nothing in the remaining questions depends
on filling it. Leave the OQ3 bullet as written.

**The scope set is SCR-0002's, landed the same day.** `spec-SCR-0002.md`
Decisions:

> Scope set: full `https://www.googleapis.com/auth/drive`. Narrow per-file
> scopes (`drive.file`) grant access only to files the app created or the user
> picked in a Google picker, which cannot back a Finder mount of an *existing*
> Drive.

Shipped in `OAuthClientConfig.defaultScopes` as
`https://www.googleapis.com/auth/drive`, `openid`, and `email`. This page does
not reopen that set. What 0002 left open — the *price* of the restricted class —
is OQ1's remaining precondition, not a scope question.

Google's current Drive scopes table (2026-07-22) puts that URI in **Restricted**:

> `https://www.googleapis.com/auth/drive` — View and manage all your Drive files.

`drive.file` is in **Non-sensitive** on the same page. `openid` and
`userinfo.email` sit on the OAuth2 / OpenID Connect rows of the scopes list
("Associate you with your personal info on Google" / "See your primary Google
Account email address"). The shipped `email` string is the OpenID Connect alias:
Google's OIDC page, Authentication URI parameters, `scope`: "If the `email`
scope value is present, the ID token includes `email` and `email_verified`
claims."

---

## OQ1 — Is the two-tier model real, and when is a price decided?

**Decision.** The two-tier Free / $4-per-month split is a **placeholder**. This
page ships **no price, no tier table, no Pro column, no trial button**. That is
the settlement, not a wait. Do not invent a dollar amount. Do not schedule a
commercial experiment as a gate. Do not block this feature.

The question as written is the wrong remainder. The repo already answered "is
the mock real?" (`docs/MARKETING-FEATURES.md` § Pricing; `OVERVIEW.md` § Market
context; R26). What it still lists as open — "when is a price decided and what
does the Pro column become" — is not a date and is not a Pro SKU. The question
that decides this page is: does `/` ship a price or a Pro column? **No.**

**Reasoning.** Public copy. `docs/MARKETING-FEATURES.md` § Pricing, verbatim:

> There is no pricing recommendation yet, and the two-tier split shown in
> `design/mocks/html/marketing-pricing.html` is a placeholder, not a decision.
>
> Until those land, treat the tier column as a working hypothesis for internal
> planning and keep it off the site.

The three preconditions that file names:

1. A commercial research pass with vendor pricing checked against each vendor's
   own page. `OVERVIEW.md` § Market context: "Before any pricing or competitive
   claim reaches the marketing site, a separate commercial research pass has to
   happen." That pass has not happened. The technical corpus is not one.
2. A distribution decision (Mac App Store commission and review vs Developer ID
   and notarization). `ORCHESTRATOR.md` still lists this as needing input.
   `docs/DEPLOYMENT.md` documents both pipelines; that is capability, not a
   choice. This page's architecture does not change either way.
3. The OAuth scope decision, "because restricted scopes carry an annual
   third-party security assessment whose cost lands on whatever this is priced
   at." The **scope** landed today (full `drive`). The **assessment class** is
   not priced.

On that class, Google's own pages do not yet agree enough to put a number on
the site. Drive scopes (2026-07-22):

> If you store restricted scope data on servers (or transmit), then you must go
> through a security assessment.

Restricted-scope verification (2026-07-17):

> If you store or transmit restricted scope data on servers, then you need to
> complete a security assessment.
>
> Apps accessing restricted data from or through a third-party server must
> undergo an annual security assessment by a Google-approved third party.

Verification requirements §5 and the Security Assessment help page state it
more broadly: "Apps requesting access to restricted scopes must" submit to an
annual assessment / "applications requesting access to restricted scopes must
undergo an annual security assessment." CASA is explicitly tiered (AL1 / AL2)
on "user, scope, and other application specific items." Which tier we pay, and
whether a client-only File Provider still pays, is the unpriced class. It is a
launch-cost input. It is not a reason to publish $4/month.

Drive's permitted application types do include us — "Backup and sync:
Platform-specific and web apps that provide local sync or automatic backup of
users' Drive files" — but that is permission to *request* the restricted scope,
not an assessment exemption and not a price.

The mock's Pro column (unlimited accounts, unlimited offline folders, exported
Docs, bandwidth limits, $4/month, 14-day trial) is the working-hypothesis tier
column in `docs/MARKETING-FEATURES.md`. It stays off the site. R16's export
wording moves with it: Google's current download guide (2026-08-10) still says
"Exported content is limited to 10 MB," and that sentence is not published
until a row that carries export is allowed to be public.

**Cost if wrong.** Publishing $4, a trial, or a Pro list makes a live commercial
claim with no vendor-checked comps, no distribution floor, and an unpriced
annual assessment. Walking it back is a public correction. Leaving the page
priceless too long delays nothing this feature is for: Google's OAuth homepage
rule does not require a price. If a later commercial pass lands a number, it
lands by updating `OVERVIEW.md` and `docs/MARKETING-FEATURES.md` in the same
change as the page — the path R26 already named.

**Spec edit.**

**R26** — replace the last sentence.

> A price appears only after a commercial research pass, a distribution
> decision, and a priced security-assessment class have all landed, **and**
> `OVERVIEW.md` and `docs/MARKETING-FEATURES.md` are updated in the same
> change. OQ1 is settled: this feature does not wait on a date or a Pro SKU.

**A3** — no change to the decision. Append:

> Settled 2026-08-15: the remainder ("when", "what Pro becomes") is not a
> date and not a SKU. The page stays priceless.

Replace the whole of **OQ1** with:

> **OQ1. — decided 2026-08-15.** The two-tier mock is a placeholder. This
> feature ships no price, no tier table, no Pro column. A price is forbidden
> until the commercial research pass, the distribution decision, and a priced
> CASA / security-assessment class have all happened, and the two grounding
> docs are updated in the same change. The scope precondition is met (full
> `drive`, restricted); the assessment class is not. This does not block the
> page.

---

## OQ2 — Is there a signed, notarized artifact and a hosted URL?

**Decision.** **No.** There is no signed, notarized artifact and no hosted
download URL. The page stays in **holding mode**. The control must not say
"Download". The compatibility line stays omitted (R19). The current holding
target, `https://github.com/fledgeling-co/scrim/releases/latest`, **404s** and
is not a publishable destination.

This is **not** a blocker on the page existing. The question as written ("is
there an artifact? this is the one blocker on the page's only job") is the
wrong question. The page's launch-dependency job is Google's production
homepage rule, which does not require a binary. The question that decides
public copy is: may `/` claim a download, or point a CTA at a URL that does
not resolve? **No.**

**Reasoning.** `docs/DEPLOYMENT.md` documents `sign.sh` → `notarize.sh` →
`build-dmg.sh` and names no release host. `docs/LAUNCH.md` § Domain is still
unchecked purchase. No `.dmg` exists in the tree. `SETUP-NEXT-STEPS.md` still
says to create `fledgeling-co/scrim` as a **private** repo. Fetched 2026-08-15,
both `https://github.com/fledgeling-co/scrim` and
`https://github.com/fledgeling-co/scrim/releases/latest` return **HTTP 404**.
`.env.example` already records the defect: "the holding target 404s for a
visitor if the repo is private, and it must not be published as-is."

R20's honesty rule is the same as R19 and R4: a missing control is honest, a
wrong destination is not. A button labelled "Follow the release on GitHub"
that 404s is the same class of lie as "Download for macOS" on `#`. Holding
mode remains the mode; the href is withheld until a URL returns 200.

Google's OAuth 2.0 Policies (modified 2026-08-05), "Host a homepage for
production apps":

> Every production app that uses OAuth 2.0 must have a publicly accessible
> home page. The homepage must include a description of the app's
> functionality, as well as links to terms of service and a privacy policy.
> The homepage must exist on a verified domain under your ownership.

Verification requirements, Homepage: the page must describe functionality, must
not be only a login page, and must link the same privacy policy as the consent
screen. No downloadable binary is in that list. Domain ownership is still
unpurchased, so the production OAuth homepage cannot be submitted yet either —
that is a domain/legal gate, not an artifact gate.

Artifact mode (label "Download for macOS", compatibility line from
`lipo` / the notarized `.dmg` / `project.yml` `deploymentTarget`) flips only
when those three fields are read off a real artifact and the URL that serves
it returns 200. Nobody has scheduled that build. Do not block the page on it.

**Cost if wrong.** Shipping "Download for macOS" without a notarized file is
the embarrassment R20 exists to prevent. Shipping "Follow the release on
GitHub" at a 404 is the same embarrassment with a softer label. Omitting the
CTA until a 200 URL exists costs one button on a page whose OAuth job is
description + legal links. Adding the button later is a one-constant change
(`NEXT_PUBLIC_DOWNLOAD_URL` + mode).

**Spec edit.**

**R20** — replace the holding-target paragraph (from "If no signed artifact"
through "OQ2 stays the blocker either way") with:

> No signed, notarized artifact exists (settled 2026-08-15). The control is in
> **holding mode**: it does not say "Download for macOS", and the compatibility
> line is omitted with it (R19). A holding href is published only when it is
> an absolute `https://` URL that returns 200; the default GitHub
> `…/releases/latest` target 404s (repo not created / private) and is not
> publishable. If no such URL is configured, the control is omitted — a
> missing CTA is honest, a 404 is not. Artifact mode is a later, same-constant
> flip when a notarized `.dmg` exists. This is not a blocker on the page
> existing: Google's production homepage rule requires a description and
> legal links, not a binary.

**Acceptance 4** — replace with:

> If a download/holding control renders, its `href` is an absolute `https://`
> URL, is not `#`, and is identical in the hero and the pricing section. In
> **artifact mode** the accessible name is the download label and the `href`
> is byte-identical to the download constant; in **holding mode** the
> accessible name does not match `/download/i` and no compatibility line
> renders. If the constant is unset — including when the only candidate URL
> does not resolve — no download/holding control renders (R20). The mode is
> read from the constant, so the pair cannot drift.

**Context**, the sentence that calls OQ2 "the one blocker on the page's only
job" — strike it. The page's launch-dependency job is the OAuth homepage, and
the download claim is withheld.

Replace the whole of **OQ2** with:

> **OQ2. — decided 2026-08-15.** There is no signed, notarized artifact and no
> hosted download URL. Holding mode, no Download label, no compatibility
> line. The GitHub releases URL 404s and is not published as a destination.
> The control is omitted until a URL returns 200. This does not block the
> page.

---

## OQ3 — Is OVERVIEW.md authored?

Already closed in the spec. See above. No edit.

---

## OQ4 — Which monitored addresses go on the site?

**Decision.** **None.** There is no product support inbox and no product
privacy inbox. The Support nav item stays **omitted**. The legal drafts keep
the "replace with a monitored address before launch" placeholder, stay
`noindex`, and are not submitted to Google. Do not publish `luke@rhodes.gg`.
Do not invent `support@scrim.app` (the domain is not purchased). Do not block
the page on buying a domain or standing up mail.

The question as written asks the owner to name two addresses. The question
that decides public copy is: may `/` claim a monitored Support or privacy
contact? **Not yet.**

**Reasoning.** `NEXT_PUBLIC_SUPPORT_EMAIL` is empty by design.
`apps/web/.env.example` and `lib/site.ts` already omit the nav item when it is
unset. `docs/LAUNCH.md` § Domain has not purchased `scrim.app` / `.com` /
`.dev`. There is no waitlist module and no support mailbox. The only
monitored address in the repo is the deploy-author address in
`docs/DEPLOYMENT.md` (`luke@rhodes.gg`). Putting a personal mailbox on a
marketing page that Google reviewers will eventually read *is* naming a
public support address. That is a claim we are not making.

Google's production homepage and brand-verification rules do require a
privacy policy with a reachable contact *when the OAuth consent screen is
submitted*. That contact is configured on the Cloud Console branding page
(verification requirements §6, "Up-to-date Project Contact Information") and
must then match the policy linked from `/`. R6 already refuses to submit the
drafts. The console support email is owner-owned launch work
(`docs/LAUNCH.md` § Legal), not a string this page invents.

When a dedicated inbox on the production domain exists, it becomes the single
constant R4 already describes, and the legal rewrite (still owner-owned) uses
the same address. Until then the honest surface is no Support item and a
draft policy that admits it has no contact.

**Cost if wrong.** Publishing an unmonitored `mailto:` is worse than no link:
users and Google reviewers write into a hole. Publishing a personal address
makes that address the public support identity of the product. Omitting both
costs one nav item and leaves the drafts stamped as drafts. Adding the
address later is the same one-constant change R4 already specified.

**Spec edit.**

**R4** — replace the last two sentences (from "OQ4 has not named" through
"a wrong one is not") with:

> No product inbox exists (settled 2026-08-15). The Support item is omitted
> rather than pointed at a personal address or an unpurchased domain. When a
> dedicated monitored inbox on the production domain exists, it is this
> constant and the item renders.

**A4** — replace with:

> No `/support` page is built. Support is omitted until a dedicated monitored
> inbox exists; then it is a `mailto:` on that inbox (R4).

**Acceptance 20** — in the human-gate list, replace "the support address in
R4's constant is the monitored one OQ4 names" with:

> no Support item renders while R4's constant is unset

Replace the whole of **OQ4** with:

> **OQ4. — decided 2026-08-15.** No monitored product address is published.
> Support is omitted. Privacy/terms keep the placeholder, stay `noindex`, and
> are not submitted. A later dedicated inbox on the production domain fills
> R4's constant; a personal address does not.

---

## OQ5 — Privacy draft vs "files never touch our servers"; which scopes?

**Decision.** The question is a false binary. Answer the two questions it
glued together.

**Scopes (already decided, recorded here so this page stops asking):** full
`https://www.googleapis.com/auth/drive` plus `openid` and `email`. That is
what the Mac app requests. `drive` is Restricted. `drive.file` cannot mount
an existing Drive.

**Which story is true:**

- Drive **file bytes** move between Google's API and this Mac. `apps/web`
  has no file API — only `GET /api/health`. The Mac app has no telemetry
  sink. Tokens live in the Keychain; the account email is read from the
  `id_token` and stored locally on `AccountRecord` (`TokenEndpoint.swift`,
  `AccountRecordStore.swift`). There is no Scrim file-sync server.
- The **marketing site** is a Vercel app. `@vercel/analytics` is mounted in
  the root layout and `cta_click` is beacons. That is website analytics, not
  Drive content, and it *is* a third-party processor.
- There is **no web account**. R3 is right. The privacy draft's "Account
  email addresses" / "to sign you in" / "sign-in codes" / "email provider" /
  "database providers", and the terms draft's Accounts and Billing sections,
  describe a SaaS that does not exist.
- The mock footnote "your files never touch our servers" is **architecturally
  true of Drive file bytes** and **false as an unqualified public sentence**:
  it erases Vercel, it has no `docs/MARKETING-FEATURES.md` row (R15 already
  cut it), and it would be read against a Restricted `drive` grant in an
  OAuth review.

**Public copy:** ship **neither** sentence. `/` does not claim "files never
touch our servers." `/privacy` and `/terms` stay the restyled drafts, behind
`noindex`, and are **not** submitted as the OAuth review policy. Reconciling
the drafts with the scopes is still owner-owned legal work
(`docs/LAUNCH.md` § Legal). This feature does not rewrite them and does not
block on that rewrite.

**Reasoning.** Google will compare the published policy to the requested
scopes. Restricted-scope verification, privacy-policy requirements:

> The privacy policy must disclose the manner in which your application
> accesses, uses, stores, or shares Google user data. The privacy policy
> must comply with the Google API Services User Data Policy and the Limited
> Use requirements for restricted scopes. You must limit your use of Google
> user data to the practices that your published privacy policy discloses.

Verification requirements, Privacy Policy: hosted on the homepage's domain,
linked from the homepage, **the same URI as the consent screen**, and it
"must disclose how your app accesses, uses, stores, and/or shares Google
user data."

The current draft discloses a web account system and does not mention Drive
at all. Submitting it against full `drive` is the review failure the spec
already named. Google's homepage rule also requires the policy link on `/`
to be the review policy — which is why R6's `noindex` plus the "Draft — not
yet reviewed" line is what makes linking the draft survivable, and why
dropping either while restyling would be a content change in the wrong
direction.

The shipped `/` already cut the mock footnote (R15: no row). Keep that cut.
A later owner rewrite of `/privacy` is what would let a carefully scoped
on-device sentence back onto the site, in the same change as a
`docs/MARKETING-FEATURES.md` row, and only after the CASA class in OQ1 is
known — because an assessment that assumes a server path would make the
unqualified claim load-bearing and false.

**Cost if wrong.** Submitting the current draft is worse than submitting
nothing: it contradicts both the scopes and the homepage. Publishing
"files never touch our servers" on `/` while requesting Restricted `drive`
and running Vercel Analytics is a Limited Use / accuracy defect Google's
reviewer is told to look for. Keeping both claims off the indexed page
costs one footnote the mock wanted. The legal rewrite can add a precise
sentence later; it cannot unsay a homepage claim that Google already
reviewed.

**Spec edit.**

**R6** — replace the sentence that ends "until OQ5 is answered" and the
sentence that defers the scope decision, with:

> They ship behind `noindex` and are not submitted to Google's OAuth review
> until an owner rewrite discloses the Mac app's actual scopes (full
> `drive`, `openid`, `email`), on-device storage of the account email and
> tokens, Drive bytes moving Google↔Mac, and the marketing site's Vercel
> Analytics as a separate processor. The scope set is SCR-0002's (settled
> 2026-08-15). This feature does not write that rewrite.

**R15 / the shipped `/` cut of the mock footnote** — no change. Record in
Context that the cut is the decision, not a gap waiting on OQ5.

Replace the whole of **OQ5** with:

> **OQ5. — decided 2026-08-15.** The question was a false binary. Scopes:
> full `drive` + `openid` + `email` (SCR-0002; `drive` is Restricted on
> Google's 2026-07-22 table). True architecture: Drive bytes Google↔Mac, no
> Scrim file server, email from the `id_token` stored locally, Vercel
> Analytics on the site only, no web account. Public copy ships neither the
> draft's web-account story nor the mock's "never touch our servers"
> footnote. Drafts stay `noindex` and are not the review policy.

**Risks**, "The privacy policy is a compliance artifact" — replace the last
clause "because it contradicts the requested scopes (OQ5)" with:

> because it describes web accounts and sign-in codes and never mentions
> Drive, while the app requests Restricted `drive`. Settled 2026-08-15:
> do not submit it.

---

## What this pass does not decide

These are not open questions on this spec, and answering them would be
inventing a commercial claim this page is forbidden to make:

- A dollar price, a trial length, or a Pro SKU.
- Mac App Store vs Developer ID as the distribution channel.
- CASA AL1 vs AL2, or whether a client-only File Provider is assessed.
- The owner-written privacy/terms text, the Cloud Console support email, or
  the production domain.

Each is a precondition or a later change. None of them blocks this feature
or belongs on `/` today.
