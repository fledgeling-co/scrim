import { expect, test } from '@playwright/test';

// Assert real content, not just "it rendered" (BP §15). Retargeted for
// spec-SCR-0003: the <h1> is now the hero headline, not the product name.

test('home renders the hero claim and the product mark', async ({ page }) => {
  await page.goto('/');
  await expect(
    page.getByRole('heading', { name: 'Your whole Drive, taking up nothing', level: 1 }),
  ).toBeVisible();
  await expect(page.getByRole('banner').getByText('Scrim', { exact: true })).toBeVisible();
});
