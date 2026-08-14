# SCR-0019 — Keep Offline, for real: the shipping pin set

**Status:** untriaged · **Surface:** macos · **Priority:** P0 (blocks a marketed feature)
**Discovered:** 2026-08-15, by out-of-family review of SCR-0010 (finding 8)

## Why this exists

`docs/MARKETING-FEATURES.md` row 3 is "Keep a folder offline — the folders you chose are still
there on a plane, and after a reboot", proof: "Content policy `downloadEagerlyAndKeepDownloaded`
with descendants inherited, plus a pin set held in our own store so it stays queryable."

**No item in the backlog builds that.** The pieces that exist all assume it:

- **SCR-0015** is explicitly "a measured spike, not a feature", and its clause 22 says
  "Neither arm's code is promoted into the shipping feature by this spike." It produces a decision
  document and instrumentation, not a pin set.
- **SCR-0010** offers the **Keep Offline** menu action and a pre-flight sheet, and its AC9–AC11 and
  AC15 assert against "the pin set" — but with nothing writing that set, those criteria compare an
  empty store to itself and go green the day the fixture is written. That is what surfaced this.
- **SCR-0016** (Free Up Space) lists "SCR-0015 (pin set and content policy)" as a dependency, and
  its clause 11 clears a pin before evicting a pinned item — so it reads and writes a set nothing
  creates.
- **SCR-0001** has the `pins` and `pin_membership` tables and R17's pinned-occupancy read.
- **SCR-0008** renders pinned roots and their totals; **SCR-0009** badges kept-offline items;
  **SCR-0014** and **SCR-0018** both reference pin state.

So seven specs read or display the pin set and none of them fills it.

## What this item must cover

Triage should settle the detail; the shape is constrained by what the others already assume.

1. **Apply the content policy.** `NSFileProviderContentPolicy.downloadEagerlyAndKeepDownloaded` on
   a pin root, with descendants `.inherited` (the default on every non-root item). The asymmetry
   `DESIGN.md` insists on holds: eviction recurses in one call, download does not, so this is a
   tracked commitment with progress and durable resume, never a sibling of Free Up Space.
2. **Own the `pins` / `pin_membership` rows** — write, clear, and keep them consistent with what the
   system has actually materialized. Membership carries a reason (SCR-0005 clause 20); this feature
   writes `pinned` and clears it, and an item leaves the working set only when no reason remains.
3. **Durable resume across restart and reboot** — the marketed claim is "after a reboot", so the
   commitment must survive process death, which is why the set is in SCR-0001's store rather than
   in memory.
4. **Recursive fill**, honestly reported: a pin root has no known byte total until its subtree is
   enumerated, so progress is counted, not predicted (SCR-0008 already says this).
5. **Unpin**, including the path SCR-0016 clause 11 needs when Free Up Space targets a pinned item.
6. **The pre-flight numbers SCR-0010 R25 renders** — byte count, item count, free-space-after.
   SCR-0001 R17 returns pinned *occupancy* (resident local bytes of existing roots), which is the
   wrong quantity for "what will this download"; this item owns the right one.

## Depends on

SCR-0005 (enumeration — you cannot fill a subtree you cannot list), SCR-0006 (fetch), SCR-0001
(the tables). SCR-0015's spike should have landed first so the winning arm is known; if it has not,
this item picks an arm, records the choice, and states that the measurement is outstanding.

## Acceptance criteria that move here

From SCR-0010, whose review found they cannot gate that spec: the store-equality halves of AC10,
AC11 and AC15, and AC9's "same byte and item counts the pin set computes". What stays in SCR-0010
is the view-model and warn/block-branch half, which that spec really does own.
