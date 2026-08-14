import { expect, test } from '@playwright/test';

// AC13, AC14 — no web font is loaded, and nothing animates (R13, R14).

test('AC13 — / loads no web font and declares no @font-face', async ({ page }) => {
  const fontRequests: string[] = [];
  page.on('request', (request) => {
    const url = request.url();
    if (
      request.resourceType() === 'font' ||
      /fonts\.(googleapis|gstatic)\.com|use\.typekit/.test(url)
    ) {
      fontRequests.push(url);
    }
  });

  await page.goto('/');
  expect(fontRequests).toEqual([]);

  const fontFaceRules = await page.evaluate(() =>
    [...document.styleSheets].reduce((count, sheet) => {
      try {
        return count + [...sheet.cssRules].filter((rule) => rule instanceof CSSFontFaceRule).length;
      } catch {
        return count; // a cross-origin sheet cannot be read; none should exist
      }
    }, 0),
  );
  expect(fontFaceRules).toBe(0);
});

test('AC14 — nothing is animating 100 ms after load under reduced motion', async ({ browser }) => {
  const context = await browser.newContext({ reducedMotion: 'reduce' });
  const page = await context.newPage();
  await page.goto('/', { waitUntil: 'load' });
  await page.waitForTimeout(100); // the sampling point is named so this is deterministic
  const running = await page.evaluate(() => document.getAnimations().length);
  expect(running).toBe(0);
  await context.close();
});
