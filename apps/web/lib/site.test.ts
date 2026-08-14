import { afterEach, beforeEach, describe, expect, it } from 'vitest';

/**
 * `lib/site.ts` computes every export at import time from `process.env`, so each case
 * sets the environment and re-imports the module. `vi.resetModules()` is what makes
 * that a fresh parse rather than a cached one — without it every case after the first
 * would silently assert against the first case's environment and pass.
 *
 * What is under test is not "does the function return an object". It is the two
 * honesty rules the spec's review pass wrote (`docs/reviews/decisions-SCR-0003.md`):
 * a control must not claim to be a download unless it is one, and a compatibility
 * line must never appear beside a link that is not the artifact it describes. Both
 * are false-public-claim guards, and until this file existed neither had a unit test
 * behind it — `apps/web`'s `test` script was an `echo`, so `pnpm -r test` exited 0
 * with nothing run.
 */

const KEYS = [
  'NEXT_PUBLIC_DOWNLOAD_URL',
  'NEXT_PUBLIC_DOWNLOAD_MODE',
  'NEXT_PUBLIC_DOWNLOAD_COMPATIBILITY',
  'NEXT_PUBLIC_SUPPORT_EMAIL',
  'NEXT_PUBLIC_APP_URL',
] as const;

const saved: Partial<Record<(typeof KEYS)[number], string | undefined>> = {};

async function loadWith(env: Partial<Record<(typeof KEYS)[number], string>>) {
  for (const key of KEYS) {
    if (env[key] === undefined) delete process.env[key];
    else process.env[key] = env[key];
  }
  const { resetModules } = await import('vitest').then((m) => ({ resetModules: m.vi.resetModules }));
  resetModules();
  return import('./site');
}

beforeEach(() => {
  for (const key of KEYS) saved[key] = process.env[key];
});

afterEach(() => {
  for (const key of KEYS) {
    if (saved[key] === undefined) delete process.env[key];
    else process.env[key] = saved[key];
  }
});

describe('downloadTarget', () => {
  it('ships no CTA at all when nothing is configured', async () => {
    const site = await loadWith({});
    // OQ2 settled: the previously-hardcoded GitHub releases URL 404s for a visitor
    // because the repo is private, and a CTA that 404s is the same class of lie as
    // "Download for macOS" on `#`. A missing control is the honest state.
    expect(site.downloadTarget.url).toBeNull();
    expect(site.downloadTarget.mode).toBe('holding');
  });

  it('needs BOTH the artifact flag and a URL before it will say "Download"', async () => {
    // The interesting half. `mode === 'artifact'` is an AND, and an implementation
    // that checked only the flag would pass a test that always supplied a URL.
    const flagOnly = await loadWith({ NEXT_PUBLIC_DOWNLOAD_MODE: 'artifact' });
    expect(flagOnly.downloadTarget.mode).toBe('holding');
    expect(flagOnly.downloadTarget.label).not.toContain('Download');

    const urlOnly = await loadWith({ NEXT_PUBLIC_DOWNLOAD_URL: 'https://example.com/scrim.dmg' });
    expect(urlOnly.downloadTarget.mode).toBe('holding');
    expect(urlOnly.downloadTarget.label).not.toContain('Download');

    const both = await loadWith({
      NEXT_PUBLIC_DOWNLOAD_MODE: 'artifact',
      NEXT_PUBLIC_DOWNLOAD_URL: 'https://example.com/scrim.dmg',
    });
    expect(both.downloadTarget.mode).toBe('artifact');
    expect(both.downloadTarget.label).toBe('Download for macOS');
    expect(both.downloadTarget.url).toBe('https://example.com/scrim.dmg');
  });

  it('treats an empty or whitespace-only value as unset', async () => {
    const site = await loadWith({
      NEXT_PUBLIC_DOWNLOAD_URL: '   ',
      NEXT_PUBLIC_DOWNLOAD_MODE: '',
    });
    expect(site.downloadTarget.url).toBeNull();
    expect(site.downloadTarget.mode).toBe('holding');
  });

  it('fails the build on a download URL that is not absolute https', async () => {
    // Asymmetric failure policy: an absent value is how the spec says "omit this",
    // but a malformed one is the defect R20 exists to prevent, so it throws rather
    // than being silently dropped.
    await expect(loadWith({ NEXT_PUBLIC_DOWNLOAD_URL: 'http://example.com/x.dmg' })).rejects.toThrow();
    await expect(loadWith({ NEXT_PUBLIC_DOWNLOAD_URL: 'not-a-url' })).rejects.toThrow();
  });
});

describe('compatibility (R20)', () => {
  it('is withheld in holding mode even when it is configured', async () => {
    // The guard with the most public consequence: a macOS floor, an architecture
    // list and a size read off an artifact that the link does not point at. It must
    // be dropped because of the MODE, not because it happens to be unset.
    const site = await loadWith({
      NEXT_PUBLIC_DOWNLOAD_COMPATIBILITY: 'macOS 26 or later · Apple silicon · 12 MB',
      NEXT_PUBLIC_DOWNLOAD_URL: 'https://example.com/notify',
    });
    expect(site.downloadTarget.mode).toBe('holding');
    expect(site.compatibility).toBeNull();
  });

  it('is carried in artifact mode', async () => {
    const site = await loadWith({
      NEXT_PUBLIC_DOWNLOAD_COMPATIBILITY: 'macOS 26 or later · Apple silicon · 12 MB',
      NEXT_PUBLIC_DOWNLOAD_MODE: 'artifact',
      NEXT_PUBLIC_DOWNLOAD_URL: 'https://example.com/scrim.dmg',
    });
    expect(site.compatibility).toBe('macOS 26 or later · Apple silicon · 12 MB');
  });
});

describe('supportEmail (R4)', () => {
  it('is null while no monitored address is named', async () => {
    const site = await loadWith({});
    expect(site.supportEmail).toBeNull();
  });

  it('fails the build on a malformed address rather than dropping it', async () => {
    await expect(loadWith({ NEXT_PUBLIC_SUPPORT_EMAIL: 'support-at-example' })).rejects.toThrow();
  });
});

describe('siteOrigin', () => {
  it('falls back to the local Caddy host', async () => {
    const site = await loadWith({});
    expect(site.siteOrigin).toBe('http://scrim.local');
  });

  it('uses the configured origin when one is set', async () => {
    const site = await loadWith({ NEXT_PUBLIC_APP_URL: 'https://scrim.app' });
    expect(site.siteOrigin).toBe('https://scrim.app');
  });
});
