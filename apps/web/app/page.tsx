import { DownloadButton } from '@/components/download-button';
import { PricingChoice } from '@/components/pricing-choice';
import { FillingMark, HeroMark, SolidMark, WovenMark } from '@/components/marks';
import { SiteHeader } from '@/components/site-header';
import { checkoutUrl, compatibility, downloadTarget } from '@/lib/site';
import { supportLinks } from '@/lib/support-links';

// One route, one scroll: nav → hero → how it works → pricing → footer (R1).
// All Server Components; the only client boundary is <DownloadButton> (R7, AC17).
//
// Every sentence below traces to a row in `docs/MARKETING-FEATURES.md` (R15).
// All ten rows are `spec'd`, which supports a present-tense description of what
// Scrim does once installed — and supports no claim about availability, adoption,
// timeline or third-party validation. Two things the mocks say are therefore
// absent here:
//
//   · "…and is never removed to save space" (how-it-works panel 3). Its mechanism
//     is the open P0 spike SCR-0015, unstarted — R17 cuts it.
//   · "Scrim talks to Google directly from your Mac — your files never touch our
//     servers" (pricing footnote). No row states it, and OQ5 records that the
//     privacy draft actively contradicts it. R15 cuts a claim rather than writing
//     a row to accommodate it.
//
// Pricing was decided on 2026-08-15 and is no longer prohibited copy: $9.99, with
// a skip that genuinely works. The two-tier Free/Pro split R26 banned was never the
// model; there is one price and one honest way past it, so nothing here implies the
// free path is lesser or temporary.

export default function Home() {
  return (
    <>
      <SiteHeader onHome />
      <main>
        <section className="shell hero" aria-labelledby="hero-title">
          <HeroMark size={88} className="hero-mark" />
          <h1 id="hero-title">Your whole Drive, taking up nothing</h1>
          <p className="lede">
            Scrim puts Google Drive in the Finder sidebar. Every file is listed, not downloaded;
            none of them use disk until you open one.
          </p>
          {/* R20: no CTA at all until a URL that returns 200 is configured (OQ2). */}
          {downloadTarget.url === null ? null : (
            <DownloadButton
              section="hero"
              href={downloadTarget.url}
              label={downloadTarget.label}
            />
          )}
          {/* R19: omitted unless every field was read off a built artifact. */}
          {compatibility === null ? null : <p className="compat">{compatibility}</p>}
        </section>

        <section id="how-it-works" className="shell section" aria-labelledby="how-it-works-title">
          <h2 id="how-it-works-title">A file can be present and weightless</h2>
          <div className="panels">
            <article className="panel">
              <div className="panel-fig">
                <WovenMark size={56} />
              </div>
              <h3>Everything shows up</h3>
              <p>
                Finder gets the names, folders and sizes, all of it. On a big Drive that listing
                takes a few minutes; nothing has downloaded.
              </p>
            </article>

            <article className="panel">
              <div className="panel-fig">
                <FillingMark size={56} />
              </div>
              <h3>Opening one fills it in</h3>
              <p>
                Double-click and macOS fetches the bytes while you wait — with a real progress pie,
                in Finder, from any app.
              </p>
            </article>

            <article className="panel">
              <div className="panel-fig">
                <SolidMark size={56} />
              </div>
              <h3>Keep what you need</h3>
              <p>
                Right-click a folder to keep it offline. It downloads in the background, and it is
                still there after a restart.
              </p>
            </article>
          </div>
        </section>

        <section id="pricing" className="shell section pricing" aria-labelledby="pricing-title">
          <SolidMark size={40} className="pricing-mark" />
          <h2 id="pricing-title">$9.99, or nothing</h2>
          <p>Same app either way. No trial, no locked features and no account to make.</p>
          <PricingChoice links={supportLinks} checkoutUrl={checkoutUrl} />
          <p className="note">Paying gets you nothing extra. That&apos;s on purpose.</p>
        </section>
      </main>
    </>
  );
}
