import { expect, test } from '@playwright/test';

// AC11 — the three token blocks resolve in the right order (R10).
// The expected values are literals here, not re-read from the page's own
// stylesheet: a test that reads the value it is asserting proves nothing.

const DARK_PAPER = 'rgb(19, 20, 23)'; // #131417, DESIGN.md § Palette
const LIGHT_PAPER = 'rgb(250, 249, 247)'; // #FAF9F7

test('AC11 — system dark with no data-theme paints the dark ground', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.goto('/');
  await expect(page.locator('html')).not.toHaveAttribute('data-theme', /.*/);
  const background = await page.evaluate(() => getComputedStyle(document.body).backgroundColor);
  expect(background).toBe(DARK_PAPER);
});

test('AC11 — data-theme="light" wins over system dark', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.goto('/');
  await page.evaluate(() => document.documentElement.setAttribute('data-theme', 'light'));
  const background = await page.evaluate(() => getComputedStyle(document.body).backgroundColor);
  expect(background).toBe(LIGHT_PAPER);
});

test('AC11 — data-theme="dark" wins over system light', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'light' });
  await page.goto('/');
  await page.evaluate(() => document.documentElement.setAttribute('data-theme', 'dark'));
  const background = await page.evaluate(() => getComputedStyle(document.body).backgroundColor);
  expect(background).toBe(DARK_PAPER);
});
