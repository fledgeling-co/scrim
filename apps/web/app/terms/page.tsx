import type { Metadata } from 'next';

import { SiteHeader } from '@/components/site-header';

// DRAFT — owner review required before publication (docs/LAUNCH.md § Legal).
// Restyled only (spec-SCR-0003 R6); content untouched and `noindex` until OQ5 is
// answered. Its `Accounts` and `Billing` sections describe a product with web
// accounts and paid plans — neither of which `/` claims — which is the same
// contradiction recorded on the privacy page.
export const metadata: Metadata = {
  title: 'Terms of Service',
  alternates: { canonical: '/terms' },
  robots: 'noindex',
};

export default function TermsPage() {
  return (
    <>
      <SiteHeader />
      <main className="shell prose">
        <h1>Terms of Service</h1>
        <p>
          <em>Draft — not yet reviewed. Last updated: 2026-08-14.</em>
        </p>
        <h2>The service</h2>
        <p>
          Mount Google Drive natively into macOS Finder — dataless files, real progress, and offline
          pinning that survives a reboot. Provided as-is during early access; features may change.
        </p>
        <h2>Accounts</h2>
        <p>
          You&apos;re responsible for activity under your account. We may suspend accounts that
          abuse the service.
        </p>
        <h2>Billing</h2>
        <p>
          Paid plans, trials, and refunds are described on the pricing page at the time of purchase.
        </p>
        <h2>Liability</h2>
        <p>
          To the extent permitted by law, liability is limited to the amount you&apos;ve paid in the
          last 12 months.
        </p>
        <h2>Contact</h2>
        <p>Replace with a monitored address before launch.</p>
      </main>
    </>
  );
}
