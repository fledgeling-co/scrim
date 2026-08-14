# SCR-conflict-handling — never overwrite

**Surface:** macos
**Pipeline:** native / logic-only
**Priority:** P1
**Source:** deep research — `claude-local.md` §5.5, `openai-gpt56.md` §1.12; mock `finder-conflict-copy.html`

## What

Detect that a file changed locally and remotely, upload the local version as a new Drive file with
a conflict name, keep the server version canonical, and surface it for resolution.

## Why

Local files may hold bytes that exist nowhere else, so last-writer-wins is data loss. Drive exposes
a monotonic `version` but the `files.update` reference documents **no conditional-write parameter**,
so read-then-write is not an atomic compare-and-swap and must not be presented as one. Comparing
`md5Checksum` suppresses the false conflicts that atomic saves generate where only mtime moved.
A framework trap sits underneath: **collision checks are case-insensitive even on case-sensitive
volumes**, while Drive permits `Report.pdf` and `report.pdf` in one folder.

## Acceptance sketch

- Concurrent local and remote edits produce two files, both intact, neither overwritten.
- A byte-identical re-save produces no conflict.
- Two Drive files differing only in case are disambiguated locally rather than colliding.
- The conflict name carries the machine name and date.
- Resolving from the menu bar removes the record without deleting user data.

## Open questions

- Do we offer a real diff, or only keep-mine / keep-theirs?
