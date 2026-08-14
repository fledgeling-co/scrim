import XCTest

@testable import AppCore

/// SCR-0013's device lane: present and explicitly skipped, with the reason named.
///
/// This feature has more of its risk on this side of the line than most. The thing most likely to
/// ship it broken — the system never asking the domain for results at all — is only observable on
/// a macOS 26 host with a domain registered *after* the factory started setting the flag, and it
/// looks exactly like Drive having no matches from every other vantage point.
final class SearchDeviceLaneTests: XCTestCase {
    /// **AC1 — a never-materialized Drive item is findable, and stays dataless.**
    ///
    /// The product claim, and the only check that sees the whole path: the system asks the domain,
    /// Drive answers, an identifier the local store had never seen renders in the results window,
    /// and the item is still absent from `enumeratorForMaterializedItems` afterwards.
    ///
    /// The `isDownloaded` half of the original criterion was struck, and deliberately: *"When using
    /// NSFileProviderReplicatedExtension, downloaded and downloading are ignored, as they can be
    /// inferred from the result of calls to fetchContentsForItemWithIdentifier"*
    /// (`NSFileProviderItem.h`). Asserting a property the system ignores proves nothing about
    /// datalessness, and reports the same value whatever the code does.
    func testAC1ANeverMaterializedItemIsFoundBySystemSearch() throws {
        throw XCTSkip(
            "AC1 is device-verified: a macOS 26 host, a signed build, a registered domain and a "
                + "real Google account. Recorded as the search-result screenshot plus the "
                + "materialized-enumerator observation. See docs/plans/plan-SCR-0013.md."
        )
    }

    /// **AC21's device half — a registered domain reports the flag set.**
    ///
    /// The gate asserts the object the factory hands `add` (`SearchAvailabilityTests`). What it
    /// cannot assert is that the system *kept* it: `supportsStringSearchRequest` cannot be read
    /// back off a fetched domain, `NSFileProviderDomain` is an immutable snapshot once registered,
    /// and `addDomain` on a re-add updates the display name and hidden state only. So the only
    /// evidence that the opt-in took is the system actually calling
    /// `searchEnumerator(for:)` — which is this check.
    func testAC21ARegisteredDomainIsAskedForSearchResults() throws {
        throw XCTSkip(
            "AC21's device half is device-verified: register a domain on macOS 26 and confirm the "
                + "extension's searchEnumerator(for:) is invoked for a Finder/Spotlight query. "
                + "A domain registered by an earlier build stays inert until its next genuine "
                + "remove-and-re-add — this spec never removes a live domain to flip the flag."
        )
    }

    /// **AC13's runtime half — macOS 14 and 15 launch and behave exactly as before.**
    ///
    /// The compile-time half is the gate: `swift build` compiles every source at the macOS 14
    /// deployment target, so an ungated search symbol fails the build rather than a user's Mac.
    /// What that cannot show is the runtime behaviour of a weak-linked protocol on a host where it
    /// does not exist. This machine is macOS 26.6.
    func testAC13aTheProductLaunchesAndBehavesNormallyOnMacOS14And15() throws {
        throw XCTSkip(
            "AC13's runtime half needs a macOS 14 or 15 host. The 14.0 build gate runs on every "
                + "`swift build` (SearchGatingScanTests pins it); the launch check does not."
        )
    }

    /// **OQ1's measurement — what a real typing session costs.**
    ///
    /// A3 (3-character minimum, 250 ms debounce) and A4 (3,000 units/min/domain) are tunable
    /// constants chosen from the header's description of per-query enumerators, not from a
    /// measurement. The number that matters is not this user's quota but the project ceiling
    /// shared across every install, and it can only be measured against a real account.
    func testOQ1TheQuotaCostOfOneTypingSession() throws {
        throw XCTSkip(
            "OQ1 is a device soak, not a gate: type a ten-character query against a real account "
                + "and count the files.list calls. A3 and A4 are constants, tunable without a "
                + "spec change."
        )
    }

    /// **OQ4's note — whether a materialized item appears twice.**
    ///
    /// Working-set members are Spotlight-indexed already, so a materialized file can be found by
    /// both the local index and this protocol. Both report the *same* identifier, which is what
    /// lets the system treat them as one item — but whether it does is only observable on a host.
    /// Filtering the working set out of Drive results would make a materialized file disappear
    /// from search whenever the local index is stale, which is the worse failure, so nothing is
    /// filtered until this is measured.
    func testOQ4AMaterializedItemIsNotDuplicatedInTheResultsWindow() throws {
        throw XCTSkip(
            "OQ4 is a device observation recorded alongside AC1, not a separate criterion."
        )
    }
}
