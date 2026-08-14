# SCR-spotlight-search — finding cloud-only files

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P2
**Source:** deep research — `gemini.md` §3 (weakly sourced), corrected against the macOS 26.5 SDK

## What

Adopt `NSFileProviderSearching` so Spotlight queries reach Drive's `files.list` and cloud-only
items become findable without being downloaded.

## Why

Historically Spotlight could only index materialized files, leaving most of a Drive invisible to
system search. `NSFileProviderSearching` is present in the shipping SDK
(`NSFileProviderSearch.h`), macOS-only — verified directly, because the only backend to mention it
sourced the claim from a vendor forum and mislabelled the OS version. Gate on availability: this
is macOS 26+ and the rest of the product targets macOS 14.

## Acceptance sketch

- A Spotlight search matches a file that has never been downloaded.
- The query is translated to a Drive `files.list` `q=` expression, not a local index scan.
- On macOS 14 and 15 the app runs unchanged with this feature absent.
- Search does not materialize the items it returns.

## Open questions

- What is the rate-limit exposure of translating every Spotlight keystroke into a Drive query?
