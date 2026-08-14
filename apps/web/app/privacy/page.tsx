import type { Metadata } from 'next';

import { SiteHeader } from '@/components/site-header';

// DRAFT — owner review required before publication (docs/LAUNCH.md § Legal).
// Apple requires a live privacy-policy URL for any App Store submission.
//
// spec-SCR-0003 R6: this feature RESTYLES the draft onto the shared layout and
// footer. The content is deliberately untouched — legal text is owner-owned and
// out of scope here. It ships behind `noindex` and is not submitted to Google's
// OAuth review until OQ5 is answered, because as written it contradicts the page
// that links it: it describes account emails and signing in, while `/` removes the
// sign-in affordance on the ground that there is no web account (R3). That
// contradiction plus the "Draft — not yet reviewed" line below is why linking this
// from the home page is survivable at all; both stay until an owner rewrites it.
export const metadata: Metadata = {
  title: 'Privacy Policy',
  alternates: { canonical: '/privacy' },
  robots: 'noindex',
};

export default function PrivacyPage() {
  return (
    <>
      <SiteHeader />
      <main className="shell prose">
        <h1>Privacy Policy</h1>
        <p>
          <em>Draft — not yet reviewed. Last updated: 2026-08-14.</em>
        </p>
        <h2>What we collect</h2>
        <p>
          Account email addresses, and the usage analytics events listed in our launch
          documentation. We do not sell personal information.
        </p>
        <h2>How it&apos;s used</h2>
        <p>
          To provide and improve Scrim, to sign you in, and to send the emails you request (sign-in
          codes, product updates you opt into).
        </p>
        <h2>Storage and processors</h2>
        <p>
          Data is stored with our hosting and database providers and processed by our email
          provider. A full processor list is available on request.
        </p>
        <h2>Your rights</h2>
        <p>You can request a copy or deletion of your data at any time.</p>
        <h2>Contact</h2>
        <p>Privacy questions: replace with a monitored address before launch.</p>
      </main>
    </>
  );
}
