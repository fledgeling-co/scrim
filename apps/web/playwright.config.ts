import { defineConfig } from '@playwright/test';

import { E2E_DOWNLOAD_URL } from './e2e/download-target';

// The project's own e2e harness — the acceptance-e2e skill builds suites in here.
// Run: pnpm --filter web test:e2e
//
// The suite runs against a PRODUCTION build by default (spec-SCR-0003). Three of
// its criteria are unmeasurable in dev: `@vercel/analytics` behaves differently
// (AC5), Next's dev-tools overlay injects its own @font-face rules that would
// fail the no-web-font assertion (AC13), and the LCP budget is a production
// number (AC12). Set E2E_DEV=1 for the faster dev-server loop, accepting that
// those three become noise.
const useDev = process.env.E2E_DEV === '1';

// OQ2 is settled: with nothing configured the page ships **no** CTA, because the
// only href anyone had 404s (`docs/reviews/decisions-SCR-0003.md`). Every CTA
// criterion — the beacon (AC5), the contrast and focus checks (AC6, AC7), the
// one-constant rule (AC4) — needs a button to exist, so the suite configures a
// URL rather than deleting them. It is set on the server AND on the test process:
// `webServer.env` reaches only the server, and a spec that cannot see the same
// value asserts against a page it is not looking at.
process.env.NEXT_PUBLIC_DOWNLOAD_URL = E2E_DOWNLOAD_URL;

export default defineConfig({
  testDir: './e2e',
  retries: 1,
  use: { baseURL: 'http://localhost:3150' },
  webServer: {
    command: useDev ? 'pnpm dev' : 'pnpm build && pnpm start',
    url: 'http://localhost:3150',
    reuseExistingServer: true,
    timeout: 180_000,
    env: { NEXT_PUBLIC_DOWNLOAD_URL: E2E_DOWNLOAD_URL },
  },
});
