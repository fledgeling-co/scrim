'use client';

import { track } from '@vercel/analytics';

// The ONLY 'use client' file under apps/web (spec-SCR-0003 R7, AC17). It exists
// for one reason: the `cta_click` beacon needs an onClick handler (R21).
// The href, label and section all arrive as props from a Server Component, so
// nothing from `lib/site.ts` is pulled into the client bundle (CP §3).

export interface DownloadButtonProps {
  /** Absolute https URL from the single download constant (R20). */
  readonly href: string;
  /** Label from the same constant — "Download…" only in artifact mode (R20). */
  readonly label: string;
  /** Which section the click came from; the `cta_click` property (R21). */
  readonly section: string;
}

export function DownloadButton({ href, label, section }: DownloadButtonProps) {
  return (
    <a
      className="btn btn-primary"
      href={href}
      target="_blank"
      rel="noopener noreferrer"
      onClick={() => track('cta_click', { section })}
    >
      {label}
    </a>
  );
}
