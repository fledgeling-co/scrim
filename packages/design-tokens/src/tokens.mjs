// SINGLE source of design tokens (BP §22). Every downstream copy (tokens.css,
// native token structs) is GENERATED from this file — never hand-edit those.
//
// Values are DESIGN.md § Palette / § Type, whose shipped implementation is
// design/mocks/html/_scrim.css. Light is the unconditional definition; `dark`
// only overrides, and the generator writes it twice so an explicit
// [data-theme] toggle wins in both directions (DESIGN.md, Palette).
//
// Two deliberate divergences from _scrim.css, both so that automated
// contrast checking can reach a verdict rather than an "incomplete":
//
//   1. `line`, `line-2` and `lamp-bg` are the OPAQUE composites of the mock's
//      rgba() values over their own ground, not the rgba() values themselves.
//      axe-core reports *incomplete* (not pass, not fail) for text over a
//      semi-transparent stack, and spec-SCR-0003 AC8 requires zero incompletes.
//      Blends: line = ink@10% over paper, line-2 = ink@6% over paper,
//      lamp-bg = lamp@8% (light) / @14% (dark) over paper.
//   2. `on-lamp-2` is added for the hover fill. It is near-black in BOTH modes
//      because `lamp-2` is a light orange in both.
//
// Measured contrast (WCAG 2.1 relative luminance), recorded here because
// spec-SCR-0003 R11 turns on these numbers:
//
//   on-lamp  #FFFFFF on light lamp  #AD5615 →  5.10:1  pass (AA normal)
//   #FFFFFF          on dark  lamp  #E08A3C →  2.67:1  FAIL — why on-lamp flips
//   on-lamp  #17191C on dark  lamp  #E08A3C →  6.60:1  pass
//   dark ink #ECEAE6 on dark  lamp  #E08A3C →  2.22:1  FAIL — so on-lamp is a
//                                                      separate token, never `ink`
//   on-lamp-2 #17191C on light lamp-2 #E08A3C → 6.60:1 pass (hover, light)
//   on-lamp-2 #17191C on dark  lamp-2 #F0A55E → 8.59:1 pass (hover, dark)
//   ink on paper      16.75:1 (light) / 15.33:1 (dark)
//   ink-2 on paper     7.74:1 (light) /  9.63:1 (dark)
//   muted on paper     5.20:1 (light) /  6.55:1 (dark)
//   muted on sunk      4.76:1 (light) /  6.82:1 (dark)
//   lamp on paper      4.85:1 (light) /  6.90:1 (dark)  — focus ring, ≥3:1
//
// The lamp is NOT darkened. DESIGN.md reserves it for materialization and the
// value gap across the fill boundary depends on it; the fix for dark mode is
// the foreground token, not the accent.

/** Light mode. Every token is defined here — nothing is dark-only. */
export const tokens = {
  color: {
    paper: '#FAF9F7',
    panel: '#FFFFFF',
    sunk: '#F1EFEB',
    ink: '#17191C',
    'ink-2': '#4A5058',
    muted: '#636A73',
    line: '#E3E1DD',
    'line-2': '#EDEBE7',
    // The lamp — the only warm colour, reserved for materialization.
    lamp: '#AD5615',
    'lamp-2': '#E08A3C',
    'lamp-bg': '#F4ECE5',
    'on-lamp': '#FFFFFF',
    'on-lamp-2': '#17191C',
    cool: '#2F6FA8', // informational, never success
    good: '#2E7D53',
    warn: '#9A6B12',
    bad: '#B4372E',
  },
  space: { xs: '4px', sm: '8px', md: '16px', lg: '24px', xl: '40px' },
  radius: { sm: '5px', md: '8px', lg: '12px' },
  font: {
    sans: '-apple-system, "SF Pro Text", "Helvetica Neue", system-ui, sans-serif',
    mono: 'ui-monospace, "SF Mono", Menlo, monospace',
  },
};

/** Dark mode overrides only. A token absent here keeps its light value. */
export const darkOverrides = {
  color: {
    paper: '#131417',
    panel: '#1B1D21',
    sunk: '#0E0F12',
    ink: '#ECEAE6',
    'ink-2': '#B6BCC4',
    muted: '#939BA5',
    line: '#2D2E32',
    'line-2': '#212227',
    lamp: '#E08A3C',
    'lamp-2': '#F0A55E',
    'lamp-bg': '#30251C',
    'on-lamp': '#17191C',
    cool: '#6BA6DC',
    good: '#57B07E',
    warn: '#D2A03F',
    bad: '#E0695E',
  },
};
