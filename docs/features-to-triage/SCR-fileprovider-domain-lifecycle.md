# SCR-fileprovider-domain-lifecycle — Finder location per Google account

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P0
**Source:** deep research — `docs/deep-research/claude-local.md` §1.2, `openai-gpt56.md` §1.3

## What

Register one `NSFileProviderDomain` per signed-in Google account so each appears as its own
entry under Locations in the Finder sidebar. Handle add, remove (with the keep-files choice),
and the case where the domain already exists after an app update.

## Why

The domain *is* the sidebar entry — there is no other way to appear in Finder, and all five
backends agree the architecture is `NSFileProviderReplicatedExtension`; Apple's own reference
says "Don't use the `NSFileProviderExtension` class in macOS". Multi-account is domain add/remove,
not app state, so getting this wrong forces a "current account" concept that should not exist.
Re-registering blindly on launch throws `NSFileWriteFileExistsError` (`gemini.md` §1).

## Acceptance sketch

- Adding an account creates a domain and the display name appears in the Finder sidebar.
- Adding a second account produces a second sidebar entry; both stay mounted simultaneously.
- Relaunching the app with an existing domain does not throw and does not duplicate the entry.
- Removing a domain with "keep files" leaves the downloaded bytes readable in a plain folder.
- Removing a domain always preserves items with unsynced local changes, whichever option is chosen.
- Testing-mode entitlement is absent from the release configuration.

## Open questions

- Do we model shared drives as separate domains or as folders inside the account domain?
- What display name — the email, or a user-editable label?
