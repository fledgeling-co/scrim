import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '@playwright/test';

import { contrastRatio } from './contrast';

// AC8, AC9, AC10 — spec-SCR-0003.

const ROUTES = ['/', '/privacy', '/terms'];
const THEMES = ['light', 'dark'] as const;

/**
 * Forcing `data-theme` rather than emulating the media query is deliberate:
 * `:root[data-theme="dark"]` is the third token block, and it is the one an
 * explicit toggle would use. Emulation alone would never exercise it.
 *
 * Then WAIT for the resulting transitions to finish. Flipping the theme changes
 * `background-color` and `color` on controls that carry a 120 ms hover
 * transition, so a computed style read on the next tick returns an interpolated
 * colour — which is neither of the two colours the page ever rests at, and which
 * differs run to run. Sampling there made both axe and getComputedStyle report
 * ratios (4.41, 3.28) that no user can ever see.
 */
async function forceTheme(page: import('@playwright/test').Page, theme: 'light' | 'dark') {
  await page.evaluate((value) => {
    document.documentElement.setAttribute('data-theme', value);
  }, theme);
  await settle(page);
}

async function settle(page: import('@playwright/test').Page) {
  await page.evaluate(async () => {
    await Promise.all(
      document.getAnimations().map((animation) => animation.finished.catch(() => undefined)),
    );
  });
}

for (const theme of THEMES) {
  for (const route of ROUTES) {
    test(`AC8 — ${route} has zero colour-contrast violations AND zero incompletes in ${theme}`, async ({
      page,
    }) => {
      await page.goto(route);
      await forceTheme(page, theme);

      const results = await new AxeBuilder({ page }).withRules(['color-contrast']).analyze();

      expect(results.violations).toEqual([]);
      // Incompletes count. axe returns *incomplete*, not *violation*, for text
      // over a gradient, an image or a semi-transparent stack — so a run with
      // zero violations can still be hiding unchecked text. This is why every
      // token that sits behind text is an opaque composite rather than an
      // rgba(): the stack is flattened in `packages/design-tokens`, not argued
      // away here.
      expect(results.incomplete).toEqual([]);
    });
  }
}

test('AC9 — the primary button clears 4.5:1 in dark, and in its light hover state', async ({
  page,
}) => {
  await page.goto('/');

  // Dark, at rest. White on the dark lamp is 2.67:1 and fails; --color-on-lamp
  // flips to near-black precisely here (R11).
  await forceTheme(page, 'dark');
  const darkRest = await page.locator('.hero a.btn-primary').evaluate((node) => {
    const style = getComputedStyle(node);
    return { color: style.color, background: style.backgroundColor };
  });
  expect(contrastRatio(darkRest.color, darkRest.background)).toBeGreaterThanOrEqual(4.5);

  // Light, hovered. Hover swaps the fill to --color-lamp-2, a light orange in
  // both themes — white on it is 2.67:1, so its foreground is near-black too.
  // axe never exercises :hover, which is why this is asserted directly.
  await forceTheme(page, 'light');
  const button = page.locator('.hero a.btn-primary');
  await button.hover();
  await settle(page);
  const lightHover = await button.evaluate((node) => {
    const style = getComputedStyle(node);
    return { color: style.color, background: style.backgroundColor };
  });
  expect(contrastRatio(lightHover.color, lightHover.background)).toBeGreaterThanOrEqual(4.5);
});

for (const route of ROUTES) {
  test(`AC10 — ${route} passes structure rules and every control is keyboard-reachable`, async ({
    page,
  }) => {
    await page.goto(route);

    const results = await new AxeBuilder({ page })
      .withRules(['heading-order', 'link-name', 'button-name', 'landmark-one-main', 'region'])
      .analyze();
    expect(results.violations).toEqual([]);

    // Every interactive element is reachable by Tab alone. Identity is the
    // element's position in document order, not its text: the hero and pricing
    // CTAs are deliberately the same label pointing at the same href (AC4), so a
    // text-and-href key would silently collapse two controls into one and report
    // full coverage while one of them was unreachable.
    const expected = await page.locator('a[href], button').count();
    const reached = new Set<number>();
    for (let index = 0; index < expected + 5; index += 1) {
      await page.keyboard.press('Tab');
      const position = await page.evaluate(() => {
        const focusables = [...document.querySelectorAll('a[href], button')];
        const active = document.activeElement;
        return active === null ? -1 : focusables.indexOf(active);
      });
      if (position >= 0) reached.add(position);
    }
    expect(reached.size).toBe(expected);

    // The focus ring itself must clear 3:1 against what sits behind it.
    await page.locator('a[href]').first().focus();
    const ring = await page.evaluate(() => {
      const active = document.activeElement;
      if (active === null) throw new Error('nothing is focused');
      return {
        outline: getComputedStyle(active).outlineColor,
        behind: getComputedStyle(document.body).backgroundColor,
      };
    });
    expect(contrastRatio(ring.outline, ring.behind)).toBeGreaterThanOrEqual(3);
  });
}
