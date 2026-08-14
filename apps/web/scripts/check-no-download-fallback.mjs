// R20 / OQ2: the download CTA must have no hardcoded fallback href.
//
// This exists because of a specific defect that shipped. `lib/site.ts` carried
// `const HOLDING_URL = 'https://github.com/fledgeling-co/scrim/releases/latest'`
// as the default when nothing was configured — and that URL returns 404, because
// the repo it names is private. So the unconfigured page, which is what would go
// out if anyone deployed, rendered two CTAs pointing at a dead page. A button
// labelled "Follow the release on GitHub" that 404s is the same class of lie as
// "Download for macOS" on `#`, which R20 already bans.
//
// The settled rule (`docs/reviews/decisions-SCR-0003.md`, OQ2): there is no
// default href. Unconfigured means no CTA at all, and a missing control is
// honest. This scan is what keeps a fallback from being reintroduced as a
// convenience — the failure is invisible in review because the code reads
// perfectly sensibly, and only resolving the URL reveals it.
//
// Run by `pnpm --filter web lint`.

import { readFileSync } from 'node:fs';

const FILE = 'lib/site.ts';

/**
 * Any absolute http(s) URL in a value position in this file is a candidate
 * fallback. Comments are stripped first, so the explanation above a rule may
 * name the offending URL without tripping it — which matters, because the
 * clearest way to document this rule is to quote the URL it was written about.
 */
const URL_IN_CODE = /['"`]https?:\/\/[^'"`]+['"`]/g;

/**
 * `http://scrim.local` is the documented local Caddy host (BP §20) and the
 * declared fallback for the canonical origin, which is metadata rather than a
 * control the user can click. It is exempt by name rather than by pattern, so a
 * second exemption has to be added deliberately.
 */
const ALLOWED = new Set(['http://scrim.local']);

function stripComments(source) {
  return source.replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');
}

const source = stripComments(readFileSync(FILE, 'utf8'));
const failures = [];

source.split('\n').forEach((line, index) => {
  URL_IN_CODE.lastIndex = 0;
  let match;
  while ((match = URL_IN_CODE.exec(line)) !== null) {
    const url = match[0].slice(1, -1);
    if (!ALLOWED.has(url)) failures.push(`${FILE}:${index + 1}  ${url}`);
  }
});

if (failures.length > 0) {
  console.error('Hardcoded URL in the site constants — the download CTA has no fallback (R20):');
  for (const failure of failures) console.error(`  ${failure}`);
  console.error('An unconfigured page ships no CTA. Set NEXT_PUBLIC_DOWNLOAD_URL instead.');
  process.exit(1);
}

console.log(`no hardcoded download fallback in ${FILE}`);
