import type { Metadata } from 'next';
import { Analytics } from '@vercel/analytics/next';

import { SiteFooter } from '@/components/site-footer';
import { siteOrigin } from '@/lib/site';
import './globals.css';

// Server Component (spec-SCR-0003 R7). The header is NOT here: on `/` its section
// links are same-page `#` anchors and elsewhere they are root-relative, and a
// layout cannot know its route without `usePathname` — which would make the whole
// banner a Client Component for nothing (CP §3). Each page renders its own
// <SiteHeader> as a sibling of <main>, so `banner` never nests inside `main`.

const description =
  'Scrim puts Google Drive in the Finder sidebar. Every file is listed, not downloaded; none of them use disk until you open one.';

export const metadata: Metadata = {
  metadataBase: new URL(siteOrigin),
  title: {
    default: 'Scrim — your whole Drive, taking up nothing',
    template: '%s — Scrim',
  },
  description,
  alternates: { canonical: '/' },
  openGraph: {
    type: 'website',
    siteName: 'Scrim',
    title: 'Scrim — your whole Drive, taking up nothing',
    description,
    url: '/',
  },
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en">
      <body>
        {children}
        <SiteFooter />
        <Analytics />
      </body>
    </html>
  );
}
