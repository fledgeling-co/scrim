# SCR-marketing-site — port the marketing page into apps/web

**Surface:** web
**Pipeline:** web-pipeline
**Priority:** P2
**Source:** owner ask; mocks `design/mocks/html/marketing-*.html`

## What

Port the hero, how-it-works and pricing mocks into the Next.js app with real copy, the download
link, and the legal pages the Google OAuth verification process requires.

## Why

Google's OAuth verification for Drive scopes requires a published privacy policy and a homepage
that matches the requesting application, so the site is a launch dependency rather than marketing
polish. The mocks already exist and were built against real reference.

## Acceptance sketch

- Hero, how-it-works and pricing render at 390 and 1440 with no horizontal overflow.
- Privacy and terms pages exist and are linked from the footer.
- The download button points at a real artifact URL.
- Lighthouse LCP under 2.5s on the hero.
- Light and dark both ship and both pass contrast.

## Open questions

- Is the two-tier pricing in the mock the actual model, or a placeholder?
