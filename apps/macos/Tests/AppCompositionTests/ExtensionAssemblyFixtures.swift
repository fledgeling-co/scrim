import AppCore
import FileProvider
import Foundation

enum ExtensionAssemblyFixtures {
    /// A well-formed identifier: `DomainIdentifier` refuses `/` and `:`, and the assembly refuses
    /// a domain it could not have minted.
    static let domainIdentifier = "8B0D4D5C-6E2A-4C77-9F30-1A2B3C4D5E6F"

    static var domain: NSFileProviderDomain {
        NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: domainIdentifier),
            displayName: "luke@rhodes.gg"
        )
    }

    /// Shaped like the real thing so `ClientID.validate` accepts it — the assembly refuses a
    /// build with no client id, and a fixture that failed that check would make every assertion
    /// below pass for the wrong reason.
    static let clientID = "000000000000-scr0020fixture.apps.googleusercontent.com"

    static let accountID = "google-sub-0020"

    static var record: AccountRecord {
        AccountRecord(
            accountID: accountID,
            email: "luke@rhodes.gg",
            displayName: "Luke Rhodes",
            domainIdentifier: DomainIdentifier(rawValue: domainIdentifier)!
        )
    }
}
