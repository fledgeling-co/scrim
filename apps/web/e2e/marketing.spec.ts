import { expect, test } from '@playwright/test';

import { E2E_DOWNLOAD_MODE, E2E_DOWNLOAD_URL } from './download-target';

// AC1, AC3, AC4, AC15, AC16, AC18, AC19 — spec-SCR-0003.
//
// The download constant lives in `lib/site.ts` behind `import 'server-only'`, so a
// test process cannot import it. The suite therefore drives it from one shared
// module that the Playwright config also passes to the server, which is what keeps
// the mode, the label and the compatibility line asserted as one thing (AC4).
//
// The product has no fallback href after OQ2 was settled: unconfigured means no
// CTA at all, not a CTA pointing somewhere dead. That default is NOT asserted
// here, because this suite runs one server with a URL configured, so a branch for
// it could never execute — an assertion that cannot fail is not a test.
// `scripts/check-no-download-fallback.mjs` covers it instead, and it fails on
// exactly the literal that used to ship.
const DOWNLOAD_MODE = E2E_DOWNLOAD_MODE;
const DOWNLOAD_URL = E2E_DOWNLOAD_URL;
const COMPATIBILITY =
  DOWNLOAD_MODE === 'artifact'
    ? (process.env.NEXT_PUBLIC_DOWNLOAD_COMPATIBILITY?.trim() ?? '')
    : '';

test('AC1 — / renders the five landmarks in order, with no price anywhere', async ({ page }) => {
  const response = await page.goto('/');
  expect(response?.status()).toBe(200);

  await expect(
    page.getByRole('heading', { name: 'Your whole Drive, taking up nothing', level: 1 }),
  ).toBeVisible();
  for (const panel of ['Everything shows up', 'Opening one fills it in', 'Keep what you need']) {
    await expect(page.getByRole('heading', { name: panel, level: 3 })).toBeVisible();
  }

  // DOM order: banner → hero → how-it-works → pricing → contentinfo (R1).
  const order = await page.evaluate(() =>
    [...document.querySelectorAll('header, .hero, #how-it-works, #pricing, footer')].map(
      (element) =>
        element.id ||
        element.className.split(' ').find((c) => c === 'hero') ||
        element.tagName.toLowerCase(),
    ),
  );
  expect(order).toEqual(['header', 'hero', 'how-it-works', 'pricing', 'footer']);

  // R26: no price, no tier table, no trial button reaches the markup. Scripts are
  // stripped first — React's flight payload is full of `$1`-style markers, and a
  // raw-HTML regex would fail the page for the framework's own serialisation
  // rather than for anything a reader can see.
  const markup = await page.evaluate(() => {
    const clone = document.body.cloneNode(true) as HTMLElement;
    clone
      .querySelectorAll('script, template, next-route-announcer, nextjs-portal')
      .forEach((n) => n.remove());
    return clone.innerHTML;
  });
  expect(markup).not.toMatch(/Start 14-day trial/i);
  expect(markup).not.toMatch(/\$\s?\d/);
  expect(markup).not.toMatch(/per month|\/month/i);
});

test('AC3 — /privacy and /terms are 200, have an h1, are footer-reachable, and are noindex', async ({
  page,
}) => {
  for (const path of ['/privacy', '/terms']) {
    const response = await page.goto(path);
    expect(response?.status()).toBe(200);
    await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
    // Next serialises `robots: 'noindex'` to exactly this content value.
    await expect(page.locator('meta[name="robots"]')).toHaveAttribute('content', /noindex/);
  }

  await page.goto('/');
  await page.getByRole('contentinfo').getByRole('link', { name: 'Privacy' }).click();
  await expect(page).toHaveURL(/\/privacy$/);

  await page.goto('/');
  await page.getByRole('contentinfo').getByRole('link', { name: 'Terms' }).click();
  await expect(page).toHaveURL(/\/terms$/);
});

test('AC4, AC19 — one download constant drives both CTAs, the label and the compat line', async ({
  page,
}) => {
  await page.goto('/');
  const ctas = page.locator('main a.btn-primary');
  await expect(ctas).toHaveCount(2);

  const hrefs = await ctas.evaluateAll((nodes) => nodes.map((n) => n.getAttribute('href')));
  expect(hrefs[0]).toBe(DOWNLOAD_URL);
  expect(hrefs[1]).toBe(hrefs[0]); // hero and pricing cannot drift apart
  expect(hrefs[0]).toMatch(/^https:\/\//);
  expect(hrefs[0]).not.toBe('#');

  const names = await ctas.evaluateAll((nodes) => nodes.map((n) => n.textContent?.trim() ?? ''));
  const compat = page.locator('.compat');

  if (DOWNLOAD_MODE === 'artifact') {
    expect(names[0]).toBe('Download for macOS');
    if (COMPATIBILITY === '') {
      await expect(compat).toHaveCount(0);
    } else {
      await expect(compat).toHaveText(COMPATIBILITY); // byte-identical to the constant
    }
  } else {
    // A button labelled Download that does not download is the same defect as `#`.
    expect(names[0]).not.toMatch(/download/i);
    await expect(compat).toHaveCount(0);
  }
});

test('AC15 — no sign-in affordance in any interactive element', async ({ page }) => {
  await page.goto('/');
  const interactive = await page
    .locator('a, button')
    .evaluateAll((nodes) =>
      nodes.map((n) => ({ name: n.textContent?.trim() ?? '', href: n.getAttribute('href') ?? '' })),
    );

  // Scoped to interactive elements on purpose. Prose may legitimately mention the
  // Google sign-in that happens inside the app, so a document-wide regex would fail
  // the page for describing its own product. What R3 actually bans is an affordance:
  // a link or button offering a sign-in this site does not have. (The how-it-works
  // copy carried such a sentence until the immediacy correction on 2026-08-15; none
  // remains today, which changes nothing about why this assertion is scoped.)
  for (const element of interactive) {
    expect(element.name).not.toMatch(/sign ?in/i);
    expect(element.href).not.toMatch(/sign-?in|login/i);
  }
});

test('AC16 — nav anchors resolve, and Support obeys the single constant', async ({ page }) => {
  await page.goto('/');
  const nav = page.getByRole('banner').getByRole('navigation');

  for (const [name, id] of [
    ['How it works', 'how-it-works'],
    ['Pricing', 'pricing'],
  ] as const) {
    const link = nav.getByRole('link', { name });
    await expect(link).toHaveAttribute('href', `#${id}`);
    await expect(page.locator(`#${id}`)).toHaveCount(1);
  }

  const support = process.env.NEXT_PUBLIC_SUPPORT_EMAIL?.trim() ?? '';
  const supportLink = nav.getByRole('link', { name: 'Support' });
  if (support === '') {
    await expect(supportLink).toHaveCount(0);
  } else {
    await expect(supportLink).toHaveAttribute('href', `mailto:${support}`);
  }
});

test('AC18 — the marks are inline SVG and the hero pulls no raster image', async ({ page }) => {
  const rasters: string[] = [];
  page.on('request', (request) => {
    if (request.resourceType() === 'image') rasters.push(request.url());
  });

  await page.goto('/');
  await expect(page.locator('.hero svg')).toHaveCount(1);
  await expect(page.locator('.panel-fig svg')).toHaveCount(3);
  await expect(page.locator('.pricing svg')).toHaveCount(1);
  await expect(page.locator('.hero img')).toHaveCount(0);
  expect(rasters).toEqual([]);
});
