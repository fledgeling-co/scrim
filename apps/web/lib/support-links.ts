import 'server-only';

/**
 * Where someone can support the work if they take the free option (pricing decided 2026-08-15).
 *
 * Hardcoded rather than environment-driven because these are stable public profiles, not
 * deployment configuration, and a missing env var here would silently drop a link rather than fail
 * a build. Every URL was read off `fledgeling.app/about` on 2026-08-15 rather than reconstructed
 * from a handle.
 *
 * **Two more were asked for and are deliberately absent: a Patreon and a sponsorship page.**
 * Neither exists on that page, and inventing a plausible URL would put a broken link on the one
 * surface where trust actually costs something. The consuming component renders a list, so adding
 * them later is one entry each and no copy changes.
 */
export const supportLinks: readonly { readonly label: string; readonly href: string }[] = [
  { label: 'GitHub', href: 'https://github.com/lprhodes' },
  { label: 'LinkedIn', href: 'https://www.linkedin.com/in/lukerhodes/' },
  { label: 'X', href: 'https://x.com/lp_rhodes' },
];

