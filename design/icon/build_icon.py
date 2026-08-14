#!/usr/bin/env python3
"""Scrim icon — Engine A, the canonical layered master.

Geometry and material are named constants so a fidelity round is a parameter
edit, not path surgery.

The device (material pun, bank #26 + overlap-as-identity, #21): a scrim is a
woven gauze that reads solid lit from the front and turns transparent lit from
behind. The mark is one gel panel whose weave CLOSES downward — thin strands
at the top with the porcelain ground bleeding through, thickening until they
merge into solid at the bottom. Every strand crossing is a real overlap that
multiplies darker, which is the Tahoe grammar's signature craft moment
(apple-28 / Photos) arrived at by the subject rather than borrowed.

Direction 2, sub-register (a): porcelain cushion + coloured gel object.
Values sampled from corpus/apple-2026/apple-23.png and apple-28.png.
"""

# ---- canvas ---------------------------------------------------------------
S = 1024                     # full-bleed canvas; the system applies the mask

# ---- ground (porcelain cushion, sampled from apple-23/28) -----------------
PORCELAIN_TOP = "#FEFEFE"
PORCELAIN_BOT = "#EFEFF1"
RIM_LIGHT     = "#FFFFFF"    # inner rim stroke around the perimeter
RIM_OPACITY   = 0.85
VIGNETTE      = "#D8D8DC"    # bottom-right falloff, very low opacity

# ---- the gel (the "lamp" — pinned by the product's shipped palette) -------
LAMP          = "#AD5615"
LAMP_LIT      = "#E08A3C"    # top-edge highlight on the solid mass
LAMP_DEEP     = "#9E4E12"    # where strands overlap and multiply

STRAND_ALPHA  = 0.62         # thin strands let the ground through
SOLID_ALPHA   = 0.94         # the merged mass at the bottom

# ---- panel geometry -------------------------------------------------------
PANEL_W   = 600              # ~59% of tile — inside the 55-65% band
PANEL_H   = 600
PANEL_R   = 96               # concentric with the squircle, not equal to it
PANEL_X   = (S - PANEL_W) / 2
PANEL_Y   = (S - PANEL_H) / 2 - 18      # optical centring: nudged up

# ---- weave ----------------------------------------------------------------
# The weave is a TEXTURE in the unfilled zone, not the mark. Making the lattice
# the whole mark produced a picnic blanket and collided with the waffle-iron
# material pun the corpus already records as taken.
WEAVE_PITCH = 46.0           # coarse: a fine mesh dies at 16px
WEAVE_W     = 9.0
WEAVE_A     = 0.26

FILL_LEVEL  = 0.52           # where materialized meets dataless, 0=top 1=bottom
FEATHER     = 0.13           # softness of that boundary, as a fraction of H
SHADOW_A    = 0.16


def lerp(a, b, t):
    return a + (b - a) * t


def build():
    L = []
    A = L.append
    A(f'<svg xmlns="http://www.w3.org/2000/svg" width="{S}" height="{S}" '
      f'viewBox="0 0 {S} {S}">')
    A('<defs>')
    A(f'<linearGradient id="ground" x1="0" y1="0" x2="0" y2="1">'
      f'<stop offset="0" stop-color="{PORCELAIN_TOP}"/>'
      f'<stop offset="1" stop-color="{PORCELAIN_BOT}"/></linearGradient>')
    A(f'<radialGradient id="vig" cx="0.5" cy="0.40" r="0.80">'
      f'<stop offset="0.5" stop-color="{VIGNETTE}" stop-opacity="0"/>'
      f'<stop offset="1" stop-color="{VIGNETTE}" stop-opacity="0.5"/>'
      f'</radialGradient>')
    # the materialized gel: lit along its own top edge, deepening to the base
    A(f'<linearGradient id="gel" x1="0" y1="0" x2="0" y2="1">'
      f'<stop offset="0" stop-color="{LAMP_LIT}"/>'
      f'<stop offset="0.45" stop-color="{LAMP}"/>'
      f'<stop offset="1" stop-color="#AC5817"/></linearGradient>')
    # the fill boundary — a soft waterline, not a hard cut
    A(f'<linearGradient id="fillmask" x1="0" y1="0" x2="0" y2="1">'
      f'<stop offset="{FILL_LEVEL-FEATHER:.3f}" stop-color="#fff" stop-opacity="0"/>'
      f'<stop offset="{FILL_LEVEL+FEATHER:.3f}" stop-color="#fff" stop-opacity="1"/>'
      f'<stop offset="1" stop-color="#fff" stop-opacity="1"/></linearGradient>')
    A('<mask id="filled"><rect x="0" y="0" width="1024" height="1024" '
      'fill="url(#fillmask)"/></mask>')
    A(f'<linearGradient id="emptymask" x1="0" y1="0" x2="0" y2="1">'
      f'<stop offset="{FILL_LEVEL-FEATHER:.3f}" stop-color="#fff" stop-opacity="1"/>'
      f'<stop offset="{FILL_LEVEL+FEATHER:.3f}" stop-color="#fff" stop-opacity="0"/>'
      f'<stop offset="1" stop-color="#fff" stop-opacity="0"/></linearGradient>')
    A('<mask id="empty"><rect x="0" y="0" width="1024" height="1024" '
      'fill="url(#emptymask)"/></mask>')
    A('<filter id="soft" x="-35%" y="-35%" width="170%" height="170%">'
      '<feGaussianBlur stdDeviation="30"/></filter>')
    A('<filter id="bloom" x="-25%" y="-25%" width="150%" height="150%">'
      '<feGaussianBlur stdDeviation="12"/></filter>')
    # (2) matte-satin body: a broad soft lift through the middle of the mass
    A('<radialGradient id="satin" cx="0.5" cy="0.42" r="0.62">'
      f'<stop offset="0" stop-color="#FFFFFF" stop-opacity="0.20"/>'
      f'<stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></radialGradient>')
    # (1) the panel edge: lit at the top, shadowed at the base
    A('<linearGradient id="edge" x1="0" y1="0" x2="0" y2="1">'
      f'<stop offset="0" stop-color="#FFFFFF" stop-opacity="0.72"/>'
      f'<stop offset="0.5" stop-color="#FFFFFF" stop-opacity="0.18"/>'
      f'<stop offset="1" stop-color="{LAMP_DEEP}" stop-opacity="0.45"/>'
      '</linearGradient>')
    A(f'<clipPath id="panelClip"><rect x="{PANEL_X}" y="{PANEL_Y}" '
      f'width="{PANEL_W}" height="{PANEL_H}" rx="{PANEL_R}"/></clipPath>')
    A('</defs>')

    # ---- bg : porcelain cushion ------------------------------------------
    A('<g id="bg">')
    A(f'<rect width="{S}" height="{S}" fill="url(#ground)"/>')
    A(f'<rect width="{S}" height="{S}" fill="url(#vig)"/>')
    A(f'<rect x="4" y="4" width="{S-8}" height="{S-8}" fill="none" '
      f'stroke="{RIM_LIGHT}" stroke-opacity="{RIM_OPACITY}" stroke-width="8"/>')
    A('</g>')

    # ---- mid : contact shadow --------------------------------------------
    A('<g id="mid">')
    A(f'<rect x="{PANEL_X+20}" y="{PANEL_Y+46}" width="{PANEL_W-40}" '
      f'height="{PANEL_H-16}" rx="{PANEL_R}" fill="#000" '
      f'fill-opacity="{SHADOW_A}" filter="url(#soft)"/>')
    A('</g>')

    # ---- fg : one panel, two materials -----------------------------------
    A('<g id="fg" clip-path="url(#panelClip)">')
    # (1) the dataless zone: frosted glass, ground bleeding through
    A(f'<rect x="{PANEL_X}" y="{PANEL_Y}" width="{PANEL_W}" height="{PANEL_H}" '
      f'rx="{PANEL_R}" fill="#FFFFFF" fill-opacity="0.62"/>')
    A(f'<rect x="{PANEL_X}" y="{PANEL_Y}" width="{PANEL_W}" height="{PANEL_H}" '
      f'rx="{PANEL_R}" fill="{LAMP}" fill-opacity="0.05"/>')
    # (2) the gauze texture, only where it is still unfilled
    A('<g mask="url(#empty)">')
    span = PANEL_W + PANEL_H
    n = int(span / WEAVE_PITCH)
    for d in (1, -1):
        for i in range(-1, n + 2):
            off = i * WEAVE_PITCH - (0 if d == 1 else PANEL_H)
            if d == 1:
                x1, y1 = PANEL_X + off - PANEL_H, PANEL_Y
                x2, y2 = PANEL_X + off, PANEL_Y + PANEL_H
            else:
                x1, y1 = PANEL_X + off, PANEL_Y
                x2, y2 = PANEL_X + off - PANEL_H, PANEL_Y + PANEL_H
            jitter = 0.72 + 0.56 * (((i * 37 + (0 if d == 1 else 19)) % 7) / 6.0)
            A(f'<line x1="{x1:.1f}" y1="{y1:.1f}" x2="{x2:.1f}" y2="{y2:.1f}" '
              f'stroke="{LAMP}" stroke-opacity="{WEAVE_A*jitter:.3f}" '
              f'stroke-width="{WEAVE_W*jitter:.2f}"/>')
    A('</g>')
    # (3) the materialized mass — the same panel, solid, revealed by the mask
    A(f'<g mask="url(#filled)">')
    A(f'<rect x="{PANEL_X}" y="{PANEL_Y}" width="{PANEL_W}" height="{PANEL_H}" '
      f'rx="{PANEL_R}" fill="url(#gel)" fill-opacity="{SOLID_ALPHA}"/>')
    A(f'<rect x="{PANEL_X}" y="{PANEL_Y}" width="{PANEL_W}" height="{PANEL_H}" '
      f'rx="{PANEL_R}" fill="url(#satin)"/>')
    A('</g>')
    A('</g>')

    # ---- highlight : rim on the panel, waterline lift, interior bloom ----
    A('<g id="highlight">')
    yfill = PANEL_Y + PANEL_H * FILL_LEVEL
    A(f'<rect x="{PANEL_X+3}" y="{PANEL_Y+3}" width="{PANEL_W-6}" '
      f'height="{PANEL_H-6}" rx="{PANEL_R-3}" fill="none" stroke="url(#edge)" '
      f'stroke-width="7"/>')
    A(f'<rect x="{PANEL_X+11}" y="{PANEL_Y+11}" width="{PANEL_W-22}" '
      f'height="{PANEL_H-22}" rx="{PANEL_R-11}" fill="none" stroke="#FFFFFF" '
      f'stroke-opacity="0.16" stroke-width="3"/>')
    # a lit meniscus exactly at the fill line — the one dramatic moment
    A(f'<g clip-path="url(#panelClip)">'
      f'<rect x="{PANEL_X}" y="{yfill-7}" width="{PANEL_W}" height="14" '
      f'fill="{LAMP_LIT}" fill-opacity="0.55" filter="url(#bloom)"/>'
      f'<rect x="{PANEL_X}" y="{yfill-2}" width="{PANEL_W}" height="4" '
      f'fill="#FFFFFF" fill-opacity="0.42"/></g>')
    A('</g>')
    A('</svg>')
    return "\n".join(L)


def build_mono():
    """Template status item: one filled shape, no colour, legible at 18pt."""
    yfill = PANEL_Y + PANEL_H * FILL_LEVEL
    L = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{S}" height="{S}" '
         f'viewBox="0 0 {S} {S}">',
         f'<defs><clipPath id="c"><rect x="{PANEL_X}" y="{PANEL_Y}" '
         f'width="{PANEL_W}" height="{PANEL_H}" rx="{PANEL_R}"/></clipPath></defs>',
         f'<g clip-path="url(#c)">',
         f'<rect x="{PANEL_X}" y="{yfill:.1f}" width="{PANEL_W}" '
         f'height="{PANEL_Y+PANEL_H-yfill:.1f}" fill="#000"/>',
         f'<g>']
    span = PANEL_W + PANEL_H
    n = int(span / WEAVE_PITCH)
    for d in (1, -1):
        for i in range(-1, n + 2):
            off = i * WEAVE_PITCH - (0 if d == 1 else PANEL_H)
            if d == 1:
                x1, y1, x2, y2 = (PANEL_X+off-PANEL_H, PANEL_Y,
                                  PANEL_X+off, PANEL_Y+PANEL_H)
            else:
                x1, y1, x2, y2 = (PANEL_X+off, PANEL_Y,
                                  PANEL_X+off-PANEL_H, PANEL_Y+PANEL_H)
            y2 = min(y2, yfill)
            L.append(f'<line x1="{x1:.1f}" y1="{y1:.1f}" x2="{x2:.1f}" '
                     f'y2="{y2:.1f}" stroke="#000" stroke-opacity="0.45" '
                     f'stroke-width="{WEAVE_W}"/>')
    L.append('</g>')
    L.append('</g>')
    L.append(f'<rect x="{PANEL_X}" y="{PANEL_Y}" width="{PANEL_W}" '
             f'height="{PANEL_H}" rx="{PANEL_R}" fill="none" stroke="#000" '
             f'stroke-width="40"/>')
    L.append('</svg>')
    return "\n".join(L)
if __name__ == "__main__":
    import pathlib
    here = pathlib.Path(__file__).parent
    (here / "icon-A.svg").write_text(build())
    (here / "icon-A-mono.svg").write_text(build_mono())
    print("wrote icon-A.svg, icon-A-mono.svg")
