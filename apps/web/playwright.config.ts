import { defineConfig } from '@playwright/test';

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

export default defineConfig({
  testDir: './e2e',
  retries: 1,
  use: { baseURL: 'http://localhost:3150' },
  webServer: {
    command: useDev ? 'pnpm dev' : 'pnpm build && pnpm start',
    url: 'http://localhost:3150',
    reuseExistingServer: true,
    timeout: 180_000,
  },
});
