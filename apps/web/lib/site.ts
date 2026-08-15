import 'server-only';

import { z } from 'zod';

// Single source for the site's public constants (spec-SCR-0003 R4, R19, R20; BP §13).
// Every value here is read from the environment, declared in `.env.example`, and
// reaches a Client Component as a prop — never by import, so `server-only` holds.
//
// The environment is a trust boundary, so it is PARSED rather than narrowed by
// hand (CP §1). Each var is read as a literal `process.env.NEXT_PUBLIC_*` member
// access first, because that is the only form Next inlines at build time —
// destructuring or dynamic indexing would leave these undefined in the bundle.
//
// Failure policy is deliberate and asymmetric. A malformed download URL or
// support address FAILS THE BUILD: this page exists to carry one working link,
// and a silently-dropped one is the defect R20 was written to prevent. An absent
// value is not a failure — absence is how R4 and R19 say "omit this".

/** '' and whitespace-only are the same as unset: an empty env var is not a value. */
const optionalText = z
  .string()
  .trim()
  .transform((value) => (value === '' ? null : value))
  .nullable()
  .default(null);

const envSchema = z.object({
  downloadUrl: optionalText.pipe(
    z
      .string()
      .refine((value) => URL.canParse(value) && value.startsWith('https://'), {
        message: 'NEXT_PUBLIC_DOWNLOAD_URL must be an absolute https:// URL',
      })
      .nullable(),
  ),
  downloadMode: optionalText.pipe(z.enum(['artifact', 'holding']).nullable()),
  compatibility: optionalText,
  supportEmail: optionalText.pipe(
    z.email({ message: 'NEXT_PUBLIC_SUPPORT_EMAIL must be an email address' }).nullable(),
  ),
  siteOrigin: optionalText.pipe(
    z
      .string()
      .refine((value) => URL.canParse(value), {
        message: 'NEXT_PUBLIC_APP_URL must be an absolute URL',
      })
      .nullable(),
  ),
});

const env = envSchema.parse({
  downloadUrl: process.env.NEXT_PUBLIC_DOWNLOAD_URL,
  downloadMode: process.env.NEXT_PUBLIC_DOWNLOAD_MODE,
  compatibility: process.env.NEXT_PUBLIC_DOWNLOAD_COMPATIBILITY,
  supportEmail: process.env.NEXT_PUBLIC_SUPPORT_EMAIL,
  siteOrigin: process.env.NEXT_PUBLIC_APP_URL,
});

/**
 * `artifact` — the URL is a signed, notarized build the button may honestly call
 * a download. `holding` — the URL is a documented holding target (a release page,
 * a notify form); the control must NOT say "Download", and the compatibility line
 * is withheld with it (R19, R20).
 *
 * Mode travels with the URL in one object so the label, the href and the
 * compatibility line cannot drift apart (AC4).
 */
export type DownloadMode = 'artifact' | 'holding';

export interface DownloadTarget {
  /** `null` when nothing publishable is configured — the CTA is then omitted. */
  readonly url: string | null;
  readonly mode: DownloadMode;
  readonly label: string;
}

/**
 * OQ2 is settled (`docs/reviews/decisions-SCR-0003.md`): no signed, notarized
 * artifact and no release host exist, and the previously-hardcoded holding target
 * `https://github.com/fledgeling-co/scrim/releases/latest` **404s** — the repo is
 * still private, so it 404s for a visitor. A CTA labelled "Follow the release on
 * GitHub" that 404s is the same class of lie as "Download for macOS" on `#`, so
 * there is no default href: an unconfigured page ships **no** CTA at all, and a
 * missing control is honest. Set `NEXT_PUBLIC_DOWNLOAD_URL` to a URL that returns
 * 200 to bring it back, and `NEXT_PUBLIC_DOWNLOAD_MODE=artifact` only once that
 * URL serves a notarized build.
 */
function resolveDownloadTarget(): DownloadTarget {
  const url = env.downloadUrl ?? null;
  return env.downloadMode === 'artifact' && url !== null
    ? { url, mode: 'artifact', label: 'Download for macOS' }
    : { url, mode: 'holding', label: 'Follow the release on GitHub' };
}

export const downloadTarget: DownloadTarget = resolveDownloadTarget();

/**
 * R19: every field of this line — the macOS floor, the architectures, the size —
 * has to be read off the built artifact, not off the mock. No artifact exists, so
 * it is unset and the line is omitted. A missing line is honest; a wrong one is not.
 * Withheld in holding mode regardless of what is configured (R20).
 */
export const compatibility: string | null =
  downloadTarget.mode === 'artifact' ? env.compatibility : null;

/**
 * R4: the Support nav item is omitted entirely while OQ4 has not named a monitored
 * address. A `mailto:` at an unwatched inbox is worse than no link at all.
 */
export const supportEmail: string | null = env.supportEmail;

/** Canonical origin for metadata. Falls back to the local Caddy host (BP §20). */
export const siteOrigin: string = env.siteOrigin ?? 'http://scrim.local';


/**
 * Where "Buy Scrim, $9.99" goes, or null while no payment is wired.
 *
 * Same rule as `downloadTarget` (R20) and for the same reason: a control that claims to take money
 * and cannot is a false public claim, so the button is absent rather than dead. Set
 * `NEXT_PUBLIC_CHECKOUT_URL` when a checkout exists.
 */
export const checkoutUrl: string | null = (() => {
  const raw = process.env.NEXT_PUBLIC_CHECKOUT_URL?.trim();
  if (!raw) return null;
  const parsed = new URL(raw);
  if (parsed.protocol !== 'https:') {
    throw new Error('NEXT_PUBLIC_CHECKOUT_URL must be an absolute https URL');
  }
  return parsed.toString();
})();
