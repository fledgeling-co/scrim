import { expect, test } from '@playwright/test';

// AC12 — median LCP < 2500 ms over five Lighthouse mobile runs against
// `next build && next start`, default throttling (Slow 4G, 4× CPU).
//
// TWO LANES, and only one of them can run here.
//
// The Lighthouse lane is SKIPPED, not deleted, and not quietly replaced with a
// weaker measurement wearing its name. Lighthouse is not installed and is not a
// dependency of this repo, and the criterion pins the harness (five runs, mobile
// preset, default throttling) precisely because a single unthrottled run
// straddles 2.5 s on noise alone. Substituting an unthrottled desktop number
// here would report a pass for a criterion nobody measured. Run it by hand:
//
//   pnpm --filter web build && pnpm --filter web start &
//   for i in 1 2 3 4 5; do \
//     npx lighthouse http://localhost:3150/ --preset=desktop=false \
//       --only-categories=performance --form-factor=mobile \
//       --output=json --output-path=/tmp/lh-$i.json --chrome-flags="--headless"; \
//   done
//   # then take the median of .audits["largest-contentful-paint"].numericValue
//
// The lane below DOES run — a PerformanceObserver reading of LCP under Playwright's
// own conditions, opt-in with PERF=1. It is a regression tripwire, not AC12: no
// CPU or network throttling is applied, so a pass here is not a pass there.

test.skip('AC12 — Lighthouse mobile median LCP < 2500 ms [UNVERIFIED: lighthouse not installed]', () => {
  // Intentionally empty. See the command above; the figure is unverified and is
  // carried to the human gate (AC20) rather than asserted by a proxy.
});

test('LCP tripwire (PERF=1) — untimed proxy for AC12, not the criterion', async ({ page }) => {
  test.skip(process.env.PERF !== '1', 'set PERF=1 to run; unthrottled, so not AC12');

  await page.goto('/', { waitUntil: 'load' });
  const lcp = await page.evaluate(
    () =>
      new Promise<number>((resolve) => {
        let latest = 0;
        new PerformanceObserver((list) => {
          for (const entry of list.getEntries()) latest = entry.startTime;
        }).observe({ type: 'largest-contentful-paint', buffered: true });
        setTimeout(() => resolve(latest), 1000);
      }),
  );

  console.log(`LCP (unthrottled, local): ${Math.round(lcp)} ms`);
  expect(lcp).toBeLessThan(2500);
});
