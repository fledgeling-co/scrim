// AC6 / R9: no literal colour anywhere in the rendered surface. Every colour must
// resolve through a token custom property, because `packages/design-tokens` is the
// single source (BP §22) — which also means a `--color-*` DEFINITION inside
// apps/web is itself a violation, not a carve-out.
//
// Scope is `app/**` and `components/**` — R9's own wording. It deliberately does
// NOT cover `e2e/**`: AC11 requires the theme test to assert the literals
// `rgb(19, 20, 23)` and `rgb(250, 249, 247)`, so a scan over all of apps/web
// would fail the repo for shipping the test the spec asks for. A test asserting a
// colour is the opposite of a component hard-coding one.
//
// Run by `pnpm --filter web lint`.

import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative } from 'node:path';

const ROOTS = ['app', 'components'];
const EXTENSIONS = ['.css', '.ts', '.tsx', '.js', '.jsx'];

/** Named CSS colours, matched only in value position so prose can say "red". */
const NAMED = [
  'aqua',
  'black',
  'blue',
  'brown',
  'crimson',
  'cyan',
  'fuchsia',
  'gold',
  'gray',
  'grey',
  'green',
  'indigo',
  'ivory',
  'khaki',
  'lime',
  'magenta',
  'maroon',
  'navy',
  'olive',
  'orange',
  'orchid',
  'pink',
  'purple',
  'red',
  'salmon',
  'silver',
  'tan',
  'teal',
  'tomato',
  'violet',
  'wheat',
  'white',
  'yellow',
];

const RULES = [
  { name: 'hex literal', re: /#[0-9a-fA-F]{3,8}\b/g },
  { name: 'colour function', re: /\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\s*\(/g },
  { name: 'named colour', re: new RegExp(`:\\s*(?:${NAMED.join('|')})\\b`, 'gi') },
  // A token definition here would put a second source next to the package one.
  {
    name: 'token definition outside packages/design-tokens',
    re: /--(?:color|space|radius|font)-[a-z0-9-]+\s*:/g,
  },
];

function walk(dir) {
  const out = [];
  for (const entry of readdirSync(dir)) {
    if (entry === 'node_modules' || entry.startsWith('.')) continue;
    const path = join(dir, entry);
    if (statSync(path).isDirectory()) out.push(...walk(path));
    else if (EXTENSIONS.some((ext) => entry.endsWith(ext))) out.push(path);
  }
  return out;
}

/**
 * Blank out comments, preserving line numbers. Documentation that explains WHY a
 * literal is wrong routinely has to quote one — `--color-on-lamp` carries #fff in
 * light and near-black in dark, and that is unexplainable without naming both.
 * Failing a file for its own reasoning would teach authors to delete the reasoning.
 */
function stripComments(source) {
  return source
    .replace(/\/\*[\s\S]*?\*\//g, (match) => match.replace(/[^\n]/g, ' '))
    .replace(/(^|[^:/])\/\/[^\n]*/g, (_match, lead) => lead);
}

const failures = [];
for (const root of ROOTS) {
  let files;
  try {
    files = walk(root);
  } catch {
    continue; // an absent directory is not a violation
  }
  for (const file of files) {
    const source = stripComments(readFileSync(file, 'utf8'));
    source.split('\n').forEach((line, index) => {
      for (const rule of RULES) {
        rule.re.lastIndex = 0;
        const match = rule.re.exec(line);
        if (match !== null) {
          failures.push(`${relative(process.cwd(), file)}:${index + 1}  ${rule.name}: ${match[0]}`);
        }
      }
    });
  }
}

if (failures.length > 0) {
  console.error('Literal colours found — use var(--color-*) from @scrim/design-tokens:');
  for (const failure of failures) console.error(`  ${failure}`);
  process.exit(1);
}

console.log(`no literal colours in ${ROOTS.join(', ')}`);
