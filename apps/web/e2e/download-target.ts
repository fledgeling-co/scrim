// The download target the e2e suite runs against, read by BOTH the Playwright
// config (which passes it to the web server it starts) and the specs (which
// assert against it). One module, because they were previously two literals that
// could drift — and when they did, the page rendered a CTA the test believed was
// absent.
//
// OQ2 (`docs/reviews/decisions-SCR-0003.md`): the product has no fallback href,
// so an unconfigured page ships no CTA. The suite configures one anyway, because
// the beacon (AC5), the contrast and focus checks (AC6, AC7) and the
// one-constant rule (AC4) all need a control to exist. `example.com` is used
// deliberately — it resolves, it is not ours, and nothing here dereferences it.
export const E2E_DOWNLOAD_URL = 'https://example.com/scrim-release';

/** Mirrors `lib/site.ts`: `artifact` only when explicitly asked for. */
export const E2E_DOWNLOAD_MODE =
  process.env.NEXT_PUBLIC_DOWNLOAD_MODE?.trim() === 'artifact' ? 'artifact' : 'holding';
