// Generates tokens.css and the native token struct from src/tokens.mjs. `--check`
// regenerates both in memory and fails on drift — wired into this package's `lint`
// script so a hand-edit can't survive the turbo gate.
//
// Emits three CSS blocks (DESIGN.md § Palette, spec-SCR-0003 R10):
//   1. :root                                   — light, unconditional
//   2. @media (prefers-color-scheme: dark)
//        :root:not([data-theme="light"])       — system dark, unless forced light
//   3. :root[data-theme="dark"]                — explicit toggle wins
// so an explicit theme wins in BOTH directions and no token is dark-only.
//
// The Swift file is the same tokens for the macOS app (spec-SCR-0008 clause 23, AC18):
// SwiftUI views reference these, never a literal hex, and the AC18 scan exempts exactly
// this one generated file.
import { readFileSync, writeFileSync, existsSync, mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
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

// --- Native (macOS) --------------------------------------------------------

const SWIFT_PATH = '../../apps/macos/Sources/AppUI/Generated/DesignTokens.swift';

/** `ink-2` → `ink2`, `on-lamp` → `onLamp`. */
function camel(name) {
  return name.replace(/-(.)/g, (_, c) => c.toUpperCase());
}

/** `#FAF9F7` → `0xFA_F9F7`, the form the Swift colour helper takes. */
function swiftHex(value) {
  const hex = value.replace('#', '').toUpperCase();
  return `0x${hex.slice(0, 2)}_${hex.slice(2)}`;
}

/** `16px` → `16`. */
function points(value) {
  return String(Number.parseFloat(value));
}

const swiftLines = [
  '// GENERATED from packages/design-tokens/src/tokens.mjs — do not hand-edit (BP §22).',
  '// Regenerate with: pnpm --filter @scrim/design-tokens build',
  '//',
  '// The single source of colour for every macOS surface (spec-SCR-0008 clause 23). This is the',
  '// ONLY file under apps/macos/Sources allowed to contain a hex colour literal, and AC18 scans',
  '// the rest of the tree to keep it that way. The foreground on the lamp FLIPS between themes —',
  '// white on the dark lamp is 2.67:1 and fails — so anything sitting on the lamp uses `onLamp`.',
  'import SwiftUI',
  '',
  '/// DESIGN.md § Palette, generated.',
  'public enum ScrimColor {',
  ...Object.entries(tokens.color).map(([name, light]) => {
    const dark = darkOverrides.color[name] ?? light;
    return `    public static let ${camel(name)} = tokenColor(light: ${swiftHex(light)}, dark: ${swiftHex(dark)})`;
  }),
  '}',
  '',
  '/// DESIGN.md spacing scale, in points.',
  'public enum ScrimSpace {',
  ...Object.entries(tokens.space).map(
    ([name, value]) => `    public static let ${camel(name)}: CGFloat = ${points(value)}`,
  ),
  '}',
  '',
  '/// DESIGN.md corner radii, in points.',
  'public enum ScrimRadius {',
  ...Object.entries(tokens.radius).map(
    ([name, value]) => `    public static let ${camel(name)}: CGFloat = ${points(value)}`,
  ),
  '}',
  '',
];

const swift = swiftLines.join('\n');

// The CSS-form values, for the one Swift file that emits a stylesheet rather than a SwiftUI view:
// SCR-0002's loopback landing page is served to a browser, so it needs `#RRGGBB` strings. It lives
// in AppCore, which AppUI depends on rather than the other way round, so it cannot reach ScrimColor.
const CORE_SWIFT_PATH = '../../apps/macos/Sources/AppCore/Generated/DesignTokenValues.swift';

const coreSwiftLines = [
  '// GENERATED from packages/design-tokens/src/tokens.mjs — do not hand-edit (BP §22).',
  '// Regenerate with: pnpm --filter @scrim/design-tokens build',
  '//',
  '// The same tokens as tokens.css, in CSS form, for Swift that emits a stylesheet rather than a',
  '// SwiftUI view. Exempt from spec-SCR-0008 AC18 for the same reason DesignTokens.swift is: this',
  '// is where the literals are allowed to live because this is where they are generated.',
  '',
  '/// DESIGN.md § Palette as `#RRGGBB` strings.',
  'public enum ScrimTokenHex {',
  ...Object.entries(tokens.color).map(
    ([name, light]) => `    public static let ${camel(name)} = "${light}"`,
  ),
  '',
  '    /// Dark-mode overrides. A token absent here keeps its light value.',
  '    public enum Dark {',
  ...Object.entries(tokens.color).map(([name, light]) => {
    const dark = darkOverrides.color[name] ?? light;
    return `        public static let ${camel(name)} = "${dark}"`;
  }),
  '    }',
  '}',
  '',
];

const coreSwift = coreSwiftLines.join('\n');

if (process.argv.includes('--check')) {
  const current = existsSync('tokens.css') ? readFileSync('tokens.css', 'utf8') : '';
  if (current !== css) {
    console.error(
      'tokens.css is out of date with src/tokens.mjs — run: pnpm --filter @scrim/design-tokens build',
    );
    process.exit(1);
  }
  for (const [path, expected] of [
    [SWIFT_PATH, swift],
    [CORE_SWIFT_PATH, coreSwift],
  ]) {
    const currentSwift = existsSync(path) ? readFileSync(path, 'utf8') : '';
    if (currentSwift !== expected) {
      console.error(
        `${path} is out of date with src/tokens.mjs — run: pnpm --filter @scrim/design-tokens build`,
      );
      process.exit(1);
    }
  }
  console.log('tokens.css and the generated Swift tokens are in sync');
} else {
  writeFileSync('tokens.css', css);
  for (const [path, contents] of [
    [SWIFT_PATH, swift],
    [CORE_SWIFT_PATH, coreSwift],
  ]) {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  }
  console.log('wrote tokens.css and the generated Swift tokens');
}
