'use client';

import { useState } from 'react';
import { track } from '@vercel/analytics';

// The second 'use client' file under apps/web, after `download-button.tsx`, and it exists for the
// same narrow reason: revealing the message needs `useState`, and nothing else here is interactive.
// The links arrive as props from the Server Component, so no constant from `lib/site.ts` is pulled
// into the client bundle (CP §3, spec-SCR-0003 R7).
//
// Pricing decided 2026-08-15: $9.99, with a skip that genuinely works. There is no trial, no
// account, no locked feature and no reduced build behind the free path, which is why the copy says
// so plainly rather than implying the free option is lesser or temporary.

export interface SupportLink {
  readonly label: string;
  readonly href: string;
}

export interface PricingChoiceProps {
  /** Verified support links. A list rather than fixed prose, so another can be added without a copy rewrite. */
  readonly links: readonly SupportLink[];
  /**
   * Absolute https checkout URL, or null while no payment is wired.
   *
   * Null renders **no buy control at all**, for the same reason R20 renders no download button
   * until a URL that returns 200 exists: a button reading "Buy Scrim, $9.99" that goes to `#`
   * claims a thing the product cannot do, and `resolveDownloadTarget` already refuses exactly that
   * shape for the download. Skipping stays available either way, because skipping genuinely works.
   */
  readonly checkoutUrl: string | null;
}

export function PricingChoice({ links, checkoutUrl }: PricingChoiceProps) {
  const [skipped, setSkipped] = useState(false);

  return (
    <div className="pricing-choice">
      {checkoutUrl === null ? null : (
        <a
          className="btn btn-primary"
          href={checkoutUrl}
          onClick={() => track('cta_click', { section: 'pricing', action: 'buy' })}
        >
          Buy Scrim, $9.99
        </a>
      )}

      {skipped ? null : (
        <button
          type="button"
          className="skip"
          onClick={() => {
            setSkipped(true);
            track('cta_click', { section: 'pricing', action: 'skip' });
          }}
        >
          Skip payment
        </button>
      )}

      {skipped ? (
        <div className="skipped" role="status">
          <p>
            Right, off you go. Same app, nothing held back, and I won&apos;t ask twice. If it does
            save you from one more &ldquo;why is this folder empty&rdquo; afternoon, there are other
            ways to be nice about it.
          </p>
          <ul className="support-links">
            {links.map((link) => (
              <li key={link.href}>
                <a href={link.href} rel="me noreferrer" target="_blank">
                  {link.label}
                </a>
              </li>
            ))}
          </ul>
        </div>
      ) : null}
    </div>
  );
}
