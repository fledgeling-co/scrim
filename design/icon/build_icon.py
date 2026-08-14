#!/usr/bin/env python3
"""Scrim icon — Engine A, the canonical layered master.

Geometry and material are named constants so a fidelity round is a parameter
edit, not path surgery.

The device: the same file, drawn twice. A pale panel and a solid one, the same
rectangle, staggered — the stand-in Finder shows you and the bytes behind it.
Where they cross, the composite is darker than either, which is the scrim: a
gauze reads solid where it doubles.

Direction 2, sub-register (a): porcelain cushion + coloured gel object, with
overlap-as-identity (device #21). Values sampled from
corpus/apple-2026/apple-23.png (Safari) and apple-28.png (Photos).

## Why the mark is two panels and not one shaped slab

The first master drew a 600x600 rounded square filled with a 45-degree
crosshatch above a solid lower half. `REVIEW-2026-08-15.md` measured it at 32px
and found it legible (37% top-to-bottom contrast) but not *distinctive*: what
reaches a 16px Finder row is a rounded square carrying a vertical gradient,
which is what a great many icons are. It also read as a vessel filled to the
halfway mark — a battery, a jar, a progress bar at 50%.

An out-of-family model rendered the candidate deformations down to 16 device
pixels and measured which survived. At 16px one device pixel is 64 source
pixels, and the floor for a feature to exist at all is about 2 device px:

- **A shallow sag in the bottom edge is dead.** An 8-20% sag on a 600px panel
  is 0.75-1.9 device px and leaves the bottom-contour range at 1px — the same
  as a flat rectangle. It becomes a new shape only at ~30%, where it reads as
  a U-pocket, i.e. another container.
- **What survives is a width change of >=2 device px held across many rows.**
- **Any such change has to be in the OUTER silhouette**, because a template is
  a mask and only the outline reaches it.
- **The vessel misread comes from the closed outline, not from the boundary
  inside it.** Battery, jar and bar are three fills of one vessel; flattening
  the internal boundary picks battery and curving it picks jar. Neither leaves
  the class, so the waterline is gone rather than redrawn.
- **A still cannot be front-lit-solid and back-lit-transparent at once.**
  Nothing puts a light behind the tile, so "transmission" is only paler paint.
  The meniscus, the interior bloom and the frosted upper half are gone.

Two attempts to satisfy that by reshaping one slab were built and rejected **by
looking at them**, which is the step the measurements do not replace: a
symmetric centre notch on a tapering panel rendered as a letter V, and a raked
top edge rendered as a flowerpot. A tapering closed quadrilateral *is* a
vessel, and no adjustment to it escapes that.

What broke the deadlock was the corpus. In apple-23 and apple-28 the coloured
figure occupies roughly three quarters of the tile on a porcelain ground, and
the identity lives in the figure's **internal structure** — a needle, a rosette
— not in the outline of a slab. Photos in particular gets its structure from
translucent forms crossing, with the crossing darker than either. That is the
grammar this file now follows, and it is what the original brief's
"overlap-as-identity" already asked for.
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
LAMP_DEEP     = "#9E4E12"    # the base of the solid panel, and the crossing

# ---- device geometry ------------------------------------------------------
# Two overlapping panels: the same object twice. Source units on the 1024
# canvas; divide by 64 for device pixels at 16px, the only scale that decides
# whether a feature exists. The floor is 2 device px = 128 source units.
#
# Sizing comes from the corpus: the coloured figure runs about three quarters of
# the tile in apple-23 and apple-28. The first master gave it 59% and asked its
# outline to carry the whole identity, which is why every fix to that outline
# produced a different object instead of a better mark.
PANEL_W = 556.0              # 8.69 device px at 16
PANEL_H = 620.0
PANEL_R = 86.0
OFFSET  = 168.0              # 2.63 device px of stagger, above the 2px floor
FIG_W   = PANEL_W + OFFSET   # 724 = 71% of the tile
FIG_H   = PANEL_H + OFFSET
FIG_X   = (S - FIG_W) / 2
FIG_Y   = (S - FIG_H) / 2 - 14          # optical centring: nudged up

# Three values, which is what the corpus overlap actually does. Both panels are
# translucent, so where they cross the composite is darker than either — the
# back panel carries the lighter gel and the front the deeper one, and the
# crossing is darker than both. An earlier pass gave both panels one gel and one
# alpha; the stagger was then visible only as an outline step, because the
# crossing came out the same value as the front panel and the figure had two
# values rather than three. That darker crossing is the mark: a scrim reads
# solid where it doubles. Composited by alpha rather than by `mix-blend-mode`,
# which resvg does not reliably honour.
BACK_A  = 0.60
FRONT_A = 0.82

SHADOW_A = 0.16


def lerp(a, b, t):
    return a + (b - a) * t


def panels():
    """The two panels, back first. `back` is the dataless state — the file you
    can see; `front` is the materialized one. They are the same rectangle, and
    the stagger is the only difference, because the product's claim is that
    these are one file rather than two.
    """
    back = (FIG_X, FIG_Y)
    front = (FIG_X + OFFSET, FIG_Y + OFFSET)
    return back, front


def build():
    (bx, by), (fx, fy) = panels()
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
    # The back panel — the file you can see. Lighter, because it is the one that
    # is not really here yet.
    A(f'<linearGradient id="gelBack" x1="0" y1="0" x2="0" y2="1">'
      f'<stop offset="0" stop-color="#F0A662"/>'
      f'<stop offset="1" stop-color="{LAMP_LIT}"/></linearGradient>')
    # The front panel — the bytes. The product's own accent, at full strength.
    A(f'<linearGradient id="gelFront" x1="0" y1="0" x2="0" y2="1">'
      f'<stop offset="0" stop-color="{LAMP_LIT}"/>'
      f'<stop offset="0.55" stop-color="{LAMP}"/>'
      f'<stop offset="1" stop-color="{LAMP_DEEP}"/></linearGradient>')
    A('<radialGradient id="satin" cx="0.42" cy="0.34" r="0.70">'
      f'<stop offset="0" stop-color="#FFFFFF" stop-opacity="0.30"/>'
      f'<stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></radialGradient>')
    A('<filter id="soft" x="-35%" y="-35%" width="170%" height="170%">'
      '<feGaussianBlur stdDeviation="26"/></filter>')
    A('</defs>')

    # ---- bg : porcelain cushion ------------------------------------------
    A('<g id="bg">')
    A(f'<rect width="{S}" height="{S}" fill="url(#ground)"/>')
    A(f'<rect width="{S}" height="{S}" fill="url(#vig)"/>')
    A(f'<rect x="4" y="4" width="{S-8}" height="{S-8}" fill="none" '
      f'stroke="{RIM_LIGHT}" stroke-opacity="{RIM_OPACITY}" stroke-width="8"/>')
    A('</g>')

    # ---- mid : contact shadow under the front panel ----------------------
    A('<g id="mid">')
    A(f'<rect x="{fx+14:.1f}" y="{fy+40:.1f}" width="{PANEL_W-28:.1f}" '
      f'height="{PANEL_H-20:.1f}" rx="{PANEL_R}" fill="#000" '
      f'fill-opacity="{SHADOW_A}" filter="url(#soft)"/>')
    A('</g>')

    # ---- fg : the same panel twice ---------------------------------------
    A('<g id="fg">')
    A(f'<rect x="{bx:.1f}" y="{by:.1f}" width="{PANEL_W}" height="{PANEL_H}" '
      f'rx="{PANEL_R}" fill="url(#gelBack)" fill-opacity="{BACK_A}"/>')
    A(f'<rect x="{fx:.1f}" y="{fy:.1f}" width="{PANEL_W}" height="{PANEL_H}" '
      f'rx="{PANEL_R}" fill="url(#gelFront)" fill-opacity="{FRONT_A}"/>')
    A('</g>')

    # ---- highlight : rim on each panel, satin on the crossing -------------
    A('<g id="highlight">')
    for (x, y) in ((bx, by), (fx, fy)):
        A(f'<rect x="{x+4:.1f}" y="{y+4:.1f}" width="{PANEL_W-8:.1f}" '
          f'height="{PANEL_H-8:.1f}" rx="{PANEL_R-4}" fill="none" '
          f'stroke="#FFFFFF" stroke-opacity="0.34" stroke-width="6"/>')
    A(f'<rect x="{bx:.1f}" y="{by:.1f}" width="{PANEL_W}" height="{PANEL_H}" '
      f'rx="{PANEL_R}" fill="url(#satin)"/>')
    A('</g>')
    A('</svg>')
    return "\n".join(L)


def build_mono():
    """Template status item, designed for **18pt** and enlarged from there.

    A template image is drawn by macOS as a mask, so it has two useful values
    and no third: opaque and transparent. Grey is partial alpha, which at 18pt
    reads as fog rather than as detail. An earlier master drew the colour
    icon's 0.45-opacity weave here; on a 600px panel at a 46px pitch those
    strands are about a fifth of a pixel once the tile is 32px, so they
    resolved to an even wash and the mark became a black blob. Measured fog
    fell from 20.5% to 6.1% when the weave came out.

    The crossing that carries the colour icon's meaning is a *density*
    difference, and a mask has no density. So the template keeps the two panels
    apart instead: both solid, with the front one knocked out of the back one
    plus a hairline of clear, so the stagger survives as geometry.

    Both are **filled**, not stroked. A stroked back panel was tried and
    measured 12.0% fog at 32px against the 6.1% the previous template reached —
    a 2-device-pixel stroke is mostly antialiased edge, and its rounded corners
    are all edge. Filling it says the same thing with no thin features, and it
    matches the colour master, where the back panel is a solid plane rather
    than an outline.
    """
    (bx, by), (fx, fy) = panels()
    gap = 30.0                  # ~1 device px of clear at 18pt: enough to part them
    return "\n".join([
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{S}" height="{S}" '
        f'viewBox="0 0 {S} {S}">',
        '<defs><mask id="cut">'
        f'<rect width="{S}" height="{S}" fill="#fff"/>'
        f'<rect x="{fx-gap:.1f}" y="{fy-gap:.1f}" width="{PANEL_W+gap*2:.1f}" '
        f'height="{PANEL_H+gap*2:.1f}" rx="{PANEL_R+gap}" fill="#000"/>'
        '</mask></defs>',
        f'<rect x="{bx:.1f}" y="{by:.1f}" width="{PANEL_W}" height="{PANEL_H}" '
        f'rx="{PANEL_R}" fill="#000" mask="url(#cut)"/>',
        f'<rect x="{fx:.1f}" y="{fy:.1f}" width="{PANEL_W}" height="{PANEL_H}" '
        f'rx="{PANEL_R}" fill="#000"/>',
        '</svg>',
    ])


if __name__ == "__main__":
    import pathlib
    here = pathlib.Path(__file__).parent
    (here / "icon-A.svg").write_text(build())
    (here / "icon-A-mono.svg").write_text(build_mono())
    print("wrote icon-A.svg, icon-A-mono.svg")
    print(f"  figure {FIG_W:.0f}x{FIG_H:.0f} source = {FIG_W/S:.0%} of the tile")
    print(f"  stagger {OFFSET:.0f} source = {OFFSET/64:.2f} device px at 16 "
          f"(floor 2.00)")
