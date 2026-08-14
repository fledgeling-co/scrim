# DESIGN.md — Scrim

The design authority. Every agent touching a Scrim surface reads this before writing UI.
The shipped implementation of it is `design/mocks/html/_scrim.css`; the 40 surfaces it
governs are inventoried in `design/mocks/html/INDEX.md`.

## The one idea

A scrim is a theatre gauze. Lit from the front it reads as a solid wall; lit from behind it
turns transparent. That is exactly a dataless file — fully present in Finder, weightless
until you look through it.

Everything below follows from that. **Presence without weight**, and the moment of
materialization is the only place the interface is allowed to be dramatic.

## The device: a fill boundary, not a lattice

One object, two materials, divided by a soft horizontal line. Above it the surface is
frosted and open, carrying a coarse 45° gauze texture through which the ground reads.
Below it the surface is fully materialized. At the line itself sits a lit meniscus — the
brightest moment in any Scrim composition, and the only one.

Two things this rules out, both learned the expensive way while building the icon:

- **Not a uniform lattice.** A crosshatch that does not close is a picnic blanket, and it
  collides with an existing material pun (the waffle-iron icon) that is already taken.
- **The boundary is identity; the weave is detail.** The gauze must be invisible below
  ~48px and the boundary must survive 16px. When the two competed, the boundary won —
  the icon failed its 16px squint until the empty zone was pushed to near-porcelain to
  widen the value gap across the line.

## The asymmetry the interaction model must express

macOS can empty a folder tree in one call — `evictItem` on a directory recurses. There is
no matching call to fill one. So:

- **Free Up Space** is instant, and reports *partial* success with named blockers, because
  eviction stops at the first non-evictable child.
- **Keep Offline** is a tracked commitment: a pre-flight size warning, progress, durable
  resume across a restart.

They are not siblings and must never be styled as a pair. A UI that presents them as two
buttons of equal weight is wrong about the product.

## Palette

Light is defined unconditionally on bare `:root`; dark only overrides, written twice so an
explicit toggle wins in both directions. No token gets its only definition inside a dark
block.

| Token | Light | Dark | Use |
|---|---|---|---|
| `--paper` | `#FAF9F7` | `#131417` | Window ground |
| `--panel` | `#FFFFFF` | `#1B1D21` | Popovers, cards |
| `--sunk` | `#F1EFEB` | `#0E0F12` | Wells, toolbars, inactive |
| `--ink` | `#17191C` | `#ECEAE6` | Primary text |
| `--muted` | `#636A73` | `#939BA5` | Metadata, never body copy |
| **`--lamp`** | **`#AD5615`** | **`#E08A3C`** | **The single warm accent** |
| `--on-lamp` | `#FFFFFF` | `#17191C` | Anything sitting *on* the lamp — it flips |
| `--cool` | `#2F6FA8` | `#6BA6DC` | Informational only — never success |
| `--good` / `--warn` / `--bad` | `#2E7D53` / `#9A6B12` / `#B4372E` | `#57B07E` / `#D2A03F` / `#E0695E` | State |

**The foreground on the lamp flips between themes.** White on the light lamp is 5.10:1; white
on the *dark* lamp is **2.67:1 and fails**. Use `--on-lamp`, never a literal `#fff`. This
shipped once because the contrast sweep only measured light mode — Obscura's media emulation
is inert, so dark has to be forced with `data-theme` instead. Measure both.

**The lamp is reserved for materialization** — progress, the fill boundary, pinned state,
the primary action. Spending it on decoration spends the one thing that means something.
One hue family per surface; the accent belongs to the focal element and nothing else.

## State is a shape, not a fill

Every state glyph must be identifiable **from its silhouette alone, in greyscale, at 16px**. Colour
and fill may reinforce a distinction; they may never carry it.

This is a rule because the mock set broke it twice independently. `finder-item-states.html` drew
Shared and Needs-attention as the same filled circle differing only by `--cool` and `--bad`.
`finder-sidebar-location.html` draws every row state as one `.pie` span differing only by
`border-style: dashed` versus `background: var(--lamp)` — so cloud-only, transferring and
on-this-Mac are the same circle. Neither survives the greyscale check SCR-0009's AC9 already
requires, and neither is a drawing mistake: both are what you get when a state set is designed as a
palette rather than as a set of shapes.

Three reasons it matters more here than in most products:

- **Finder renders our badges at 16pt** in list view, where a 1px border style is not a distinction.
- **Increased-contrast and greyscale accessibility modes** flatten exactly the cue these rely on.
- **Only one `Badge` decoration is displayed per item** (the header says so), so the single glyph we
  are allowed has to carry its meaning unaided.

Design each state as a distinct outline first, in black on white, and only then assign colour. The
menu bar's transfer rows already do this correctly — `↓` and `↑` are different shapes before they
are anything else — and that is the standard for the rest.

## Type

Native stack: `-apple-system, "SF Pro Text"` for UI, `ui-monospace, "SF Mono"` for numbers,
identifiers, states and timings. Tabular figures on any column of numbers. Body 13px in
chrome, 12.5px in dense lists. Never below 11px.

Per-row transfer state is **always mono** — it is a status vocabulary, not prose.

## Motion

One rule: motion is semantic or it is cut. An animation is admissible only if it lets the
reader perceive something a static frame cannot. The weave closing is the sanctioned motion;
everything else is a state change.

Reduced-motion is the baseline, not an afterthought: build static first, add motion under
`prefers-reduced-motion: no-preference` so an unsupporting environment fails safe.

## Writing

- **Headings on content surfaces are claims, not labels.** A reader should be able to
  disagree with one.
- **The copy is about Drive and this Mac, never about our sync engine.** "18,402 items" is
  about the user's Drive. "Enumerated 18,402 records" is about us.
- **Say what the system did and what it means.** "macOS removed the local copies of files
  you had opened but not kept offline" beats "cache evicted".
- **Three of the four failure classes are not faults.** Rate limiting, automatic eviction
  and offline are normal operation. Presenting them as errors generates support load for a
  system working correctly.
- Never blame the user; name the fix. Buttons say the outcome, never "OK".

## What the interface must never imply

- That quitting the menu bar app stops sync. It does not — the extension is the engine.
- That a Google Doc is a file you can edit offline. It has no checksum and no revision id,
  and exporting it is a capped conversion.
- That "Free Up Space" and "Keep Offline" are opposites.
- That a conflict was resolved by choosing. Both versions survive; the user deletes one.
