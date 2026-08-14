import { expect, test } from '@playwright/test';

// AC5 — each CTA emits exactly one `cta_click` carrying a non-empty section (R21).
//
// Divergence from AC5's wording, and why. AC5 prefers intercepting the beacon at
// `/_vercel/insights/event`; the same criterion allows "or with the beacon
// stubbed", which is the lane taken here. @vercel/analytics no-ops its network
// call outside a Vercel deployment, so the beacon never leaves in dev OR in a
// local production build — a route interception would assert on a request that
// this harness can never produce. `window.va` is the package's own transport
// entry point, so stubbing it observes the call the application actually makes.
// What the delivery to Vercel does, only a deployment can show (plan, Boundaries).

interface RecordedEvent {
  readonly name: string;
  readonly properties: Record<string, unknown>;
}

// The package's own transport signature: `window.va(command, payload)` — also
// called with 'pageview' and 'beforeSend', so the stub must tolerate all three.
type VaPayload = { name?: string; data?: Record<string, unknown> };

declare global {
  interface Window {
    __events?: RecordedEvent[];
    va?: (command: string, payload?: VaPayload | null) => void;
  }
}

test.beforeEach(async ({ page }) => {
  await page.addInitScript(() => {
    window.__events = [];
    window.va = (command, payload) => {
      // 'pageview' and 'beforeSend' come through the same entry point; only
      // 'event' carries the { name, data } shape this test records.
      if (command !== 'event' || typeof payload !== 'object' || payload === null) return;
      const event: VaPayload = payload;
      window.__events?.push({ name: event.name ?? '', properties: event.data ?? {} });
    };
  });
});

for (const section of ['hero', 'pricing'] as const) {
  test(`AC5 — the ${section} CTA emits exactly one cta_click`, async ({ page }) => {
    await page.goto('/');
    await page.locator(`#${section === 'hero' ? 'hero-title' : 'pricing-title'}`).waitFor();

    const cta =
      section === 'hero'
        ? page.locator('.hero a.btn-primary')
        : page.locator('.pricing a.btn-primary');
    await cta.click();

    const events = await page.evaluate(() => window.__events ?? []);
    const clicks = events.filter((event) => event.name === 'cta_click');
    expect(clicks).toHaveLength(1);
    expect(clicks[0]?.properties.section).toBe(section);
    expect(String(clicks[0]?.properties.section ?? '')).not.toBe('');
  });
}
