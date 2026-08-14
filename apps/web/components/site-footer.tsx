import Link from 'next/link';

// Server Component (R7). The contentinfo landmark on `/`, `/privacy` and `/terms`
// (R5) — it is what makes the two legal pages reachable from the home page, which
// is in turn what Google's OAuth verification review reads.
//
// No year is rendered: `new Date()` during render is non-deterministic and is
// exactly the hydration trap CP §3 names.

export function SiteFooter() {
  return (
    <footer className="site-footer">
      <div className="shell site-footer-inner">
        <span className="footer-brand">Scrim</span>
        <nav aria-label="Legal">
          <Link href="/privacy">Privacy</Link>
          <Link href="/terms">Terms</Link>
        </nav>
      </div>
    </footer>
  );
}
