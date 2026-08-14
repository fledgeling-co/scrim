# SCR-local-change-upload — saving, creating, moving and deleting

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P0
**Source:** deep research — `claude-local.md` §2.1, §5.4, `openai-gpt56.md` §1.6

## What

`createItem`, `modifyItem` and `deleteItem` mapped onto Drive resumable uploads and metadata
updates, with the transfer queue persisting across extension restarts.

## Why

File Provider is the authoritative local-change channel; a parallel FSEvents watcher would create
contradictory change detection. **Atomic saves are already handled for us** — the kernel detects
safe saves and remaps identifiers, so TextEdit and Office writes arrive as `modifyItem`, not
delete+create. Do not implement rename heuristics; they fight the framework. Uploads above 5 MB
must be resumable, in 256 KB chunk multiples, and **any 4xx mid-session means restarting the whole
upload**. Returning `false` from `createItem`'s completion handler suppresses a redundant fetch
immediately after upload.

## Acceptance sketch

- Saving from TextEdit produces exactly one `modifyItem` and one Drive revision — never a duplicate file.
- A 2 GB upload survives a network drop and resumes from the persisted byte offset.
- Killing the extension mid-upload resumes rather than restarting, and never uploads twice.
- Rename and move issue a metadata-only update with no content transfer.
- Deleting in Finder trashes in Drive per the configured policy.
- `createItem` does not trigger an immediate re-download of what was just uploaded.

## Open questions

- Delete means trash or permanent delete? Trash is safer; make it a setting or fix it?
- How do we surface a file that exceeds the 750 GB daily upload cap?
