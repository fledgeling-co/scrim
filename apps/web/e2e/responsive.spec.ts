import { expect, test } from '@playwright/test';

// AC2 — no horizontal overflow on any route at either end of the range (R24).
// The mocks' fixed 920px panels and repeat(3,1fr) grids are replaced with fluid
// equivalents that stack; this is what proves it.

const ROUTES = ['/', '/privacy', '/terms'];
const VIEWPORTS = [
  { name: '390x844', width: 390, height: 844 },
  { name: '1440x900', width: 1440, height: 900 },
];

for (const viewport of VIEWPORTS) {
  for (const route of ROUTES) {
    test(`AC2 — ${route} does not scroll horizontally at ${viewport.name}`, async ({ page }) => {
      await page.setViewportSize({ width: viewport.width, height: viewport.height });
      await page.goto(route);
      const overflows = await page.evaluate(
        () => document.documentElement.scrollWidth > window.innerWidth,
      );
      expect(overflows).toBe(false);
    });
  }
}

// A companion to AC2 rather than a criterion of its own. `scrollWidth <=
// innerWidth` is satisfied perfectly by content with NO side gutter at all, so
// the overflow assertion alone passed a page whose panels ran edge-to-edge at
// 390px. This asserts the gutter the overflow test cannot see.
for (const route of ROUTES) {
  test(`layout guard — ${route} keeps a side gutter at 390px`, async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto(route);
    const gutters = await page.evaluate(() => {
      const targets = [...document.querySelectorAll('.shell')];
      return targets.map((element) => {
        const rect = element.getBoundingClientRect();
        const style = getComputedStyle(element);
        // Longhands, never the `padding` shorthand: a shorthand read returns 0px
        // on an element whose CSS sets a value, which would pass this silently.
        return Math.min(
          rect.left + Number.parseFloat(style.paddingLeft),
          window.innerWidth - rect.right + Number.parseFloat(style.paddingRight),
        );
      });
    });
    expect(gutters.length).toBeGreaterThan(0);
    for (const gutter of gutters) expect(gutter).toBeGreaterThanOrEqual(16);
  });
}
