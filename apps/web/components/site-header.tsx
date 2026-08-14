import Link from 'next/link';

import { SolidMark } from '@/components/marks';
import { supportEmail } from '@/lib/site';

// Server Component (spec-SCR-0003 R7). The banner landmark for every route.
//
// R3: there is no "Sign in" item. Scrim has no web account — the only sign-in is
// the Google OAuth flow that runs inside the macOS app after download (SCR-0002),
// and a sign-in affordance in a site header promises a surface that does not exist.
//
// R4: "Support" renders only when NEXT_PUBLIC_SUPPORT_EMAIL is set. OQ4 has not
// named a monitored address, so by default there is no Support item.

export interface SiteHeaderProps {
  /**
   * True on `/`, where the section links are same-page `#` anchors (R2, AC16).
   * False elsewhere, where they become root-relative `<Link>` navigations —
   * `#how-it-works` from `/privacy` points at nothing.
   */
  readonly onHome?: boolean;
}

export function SiteHeader({ onHome = false }: SiteHeaderProps) {
  const brand = (
    <>
      <SolidMark size={16} className="brand-mark" />
      <span>Scrim</span>
    </>
  );

  return (
    <header className="site-header">
      <div className="shell site-header-inner">
        {onHome ? (
          <span className="brand">{brand}</span>
        ) : (
          <Link className="brand" href="/">
            {brand}
          </Link>
        )}

        <nav aria-label="Sections">
          {onHome ? (
            <>
              <a href="#how-it-works">How it works</a>
              <a href="#pricing">Pricing</a>
            </>
          ) : (
            <>
              <Link href="/#how-it-works">How it works</Link>
              <Link href="/#pricing">Pricing</Link>
            </>
          )}
          {/* mailto stays an <a>, never a <Link> (CP §3). */}
          {supportEmail === null ? null : <a href={`mailto:${supportEmail}`}>Support</a>}
        </nav>
      </div>
    </header>
  );
}
