// Generates tokens.css from src/tokens.mjs. `--check` regenerates in memory and
// fails on drift — wired into this package's `lint` script so a hand-edit can't
// survive the turbo gate.
//
// Emits three blocks (DESIGN.md § Palette, spec-SCR-0003 R10):
//   1. :root                                   — light, unconditional
//   2. @media (prefers-color-scheme: dark)
//        :root:not([data-theme="light"])       — system dark, unless forced light
//   3. :root[data-theme="dark"]                — explicit toggle wins
// so an explicit theme wins in BOTH directions and no token is dark-only.
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { tokens, darkOverrides } from './src/tokens.mjs';

/** @param {Record<string, Record<string, string>>} groups @param {string} indent */
function declarations(groups, indent) {
  const out = [];
  for (const [group, values] of Object.entries(groups)) {
    for (const [name, value] of Object.entries(values)) {
      out.push(`${indent}--${group}-${name}: ${value};`);
    }
  }
  return out;
}

const lines = [
  ':root {',
  ...declarations(tokens, '  '),
  '}',
  '',
  '@media (prefers-color-scheme: dark) {',
  '  :root:not([data-theme="light"]) {',
  ...declarations(darkOverrides, '    '),
  '  }',
  '}',
  '',
  ':root[data-theme="dark"] {',
  ...declarations(darkOverrides, '  '),
  '}',
  '',
];

const css = `/* GENERATED from src/tokens.mjs — do not hand-edit (BP §22). */\n${lines.join('\n')}`;

if (process.argv.includes('--check')) {
  const current = existsSync('tokens.css') ? readFileSync('tokens.css', 'utf8') : '';
  if (current !== css) {
    console.error(
      'tokens.css is out of date with src/tokens.mjs — run: pnpm --filter @scrim/design-tokens build',
    );
    process.exit(1);
  }
  console.log('tokens.css is in sync');
} else {
  writeFileSync('tokens.css', css);
  console.log('wrote tokens.css');
}
