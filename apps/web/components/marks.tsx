// The gauze marks, inline SVG (spec-SCR-0003 R12, AC18) — no raster art anywhere
// on the page. Construction is lifted from the mocks: a 45° cross-hatch `<pattern>`
// stroked in `currentColor`, over a rounded square whose lower band is solid.
//
// That is the one idea (DESIGN.md § The device): above the fill boundary the
// surface is woven and the ground reads through it; below it the surface is
// materialized. Colour comes from `--color-lamp` on the wrapper and reaches the
// geometry as `currentColor`, so the mark flips with the theme for free.
//
// Every `<pattern>` id is unique per mark — two identical ids in one document
// silently make the second reference resolve to the first.
//
// Server Components: no state, no handlers (R7).

const WEAVE_STROKE = 0.6;

function Gauze({ id }: { readonly id: string }) {
  return (
    <defs>
      <pattern id={id} width="3" height="3" patternUnits="userSpaceOnUse">
        <path d="M0 0L3 3M3 0L0 3" stroke="currentColor" strokeWidth={WEAVE_STROKE} />
      </pattern>
    </defs>
  );
}

interface MarkProps {
  readonly size: number;
  readonly className?: string;
}

/** Hero: the full device — woven above the boundary, solid below it. */
export function HeroMark({ size, className }: MarkProps) {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 18 18"
      className={className}
      aria-hidden="true"
      focusable="false"
    >
      <Gauze id="scrim-gauze-hero" />
      <rect
        x="2"
        y="2"
        width="14"
        height="14"
        rx="3.5"
        fill="none"
        stroke="currentColor"
        strokeWidth="1.3"
      />
      <rect x="2" y="11" width="14" height="5" fill="currentColor" opacity=".92" />
      <rect x="2" y="2" width="14" height="9" fill="url(#scrim-gauze-hero)" opacity=".55" />
    </svg>
  );
}

/** Panel 1 — everything shows up: fully woven, nothing materialized. */
export function WovenMark({ size, className }: MarkProps) {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 18 18"
      className={className}
      aria-hidden="true"
      focusable="false"
    >
      <Gauze id="scrim-gauze-woven" />
      <rect
        x="2"
        y="2"
        width="14"
        height="14"
        rx="3.5"
        fill="none"
        stroke="currentColor"
        strokeWidth="1.2"
      />
      <rect x="2" y="2" width="14" height="14" fill="url(#scrim-gauze-woven)" opacity=".5" />
    </svg>
  );
}

/** Panel 2 — opening one fills it in: the boundary mid-rise. */
export function FillingMark({ size, className }: MarkProps) {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 18 18"
      className={className}
      aria-hidden="true"
      focusable="false"
    >
      <Gauze id="scrim-gauze-filling" />
      <rect
        x="2"
        y="2"
        width="14"
        height="14"
        rx="3.5"
        fill="none"
        stroke="currentColor"
        strokeWidth="1.2"
      />
      <rect x="2" y="9" width="14" height="7" fill="currentColor" opacity=".92" />
      <rect x="2" y="2" width="14" height="7" fill="url(#scrim-gauze-filling)" opacity=".5" />
    </svg>
  );
}

/** Panel 3 and the pricing section — fully materialized. No pattern, no id. */
export function SolidMark({ size, className }: MarkProps) {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 18 18"
      className={className}
      aria-hidden="true"
      focusable="false"
    >
      <rect x="2" y="2" width="14" height="14" rx="3.5" fill="currentColor" opacity=".92" />
    </svg>
  );
}
