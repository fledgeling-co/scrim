# SCR-enumeration-and-sync-anchor — listing Drive and tracking changes

**Surface:** macos
**Pipeline:** native / logic-only
**Priority:** P0
**Source:** deep research — `claude-local.md` §1.4, `openai-gpt56.md` §1.4

## What

The root, folder and working-set enumerators, paginated, with Drive's `startPageToken` serialised
as the File Provider sync anchor. Includes the delta loop through `changes.list` and signalling
the right containers afterwards.

## Why

The mapping is direct and load-bearing: **our sync anchor is Drive's page token.** The working set
must contain every materialized item or remote updates never reach local copies. Enumeration is
paginated by design and maps one-to-one onto Drive's `nextPageToken`, which is also the defence
against memory pressure. A rejected token must surface as `syncAnchorExpired` so the system
re-enumerates rather than silently drifting; Google does not document whether page tokens ever
expire, so this path must exist regardless.

## Acceptance sketch

- Root enumeration returns My Drive, shared drives and trash as distinct containers.
- A folder with 5,000 children enumerates in pages, honouring the system's suggested batch size.
- A remote change made in the Drive web UI appears in Finder within the configured poll interval.
- An invalidated page token produces `syncAnchorExpired` and a clean re-enumeration.
- Item identifiers are Drive file ids; renaming or moving a file does not change its identifier.
- Peak memory during a 100,000-item enumeration stays flat rather than scaling with item count.

## Open questions

- A file with multiple parents: pick a canonical parent deterministically, or surface as symlinks?
- How do we scope page tokens per shared drive versus per user?
