import Foundation

/// The four `NSFileProviderDomain` properties this feature reads, as a value we can construct.
///
/// `NSFileProviderDomain` is an **immutable snapshot** — a retained instance never reflects a
/// later `disconnect` or `displayName` update, which is why every assertion in this feature is
/// made against a freshly fetched one. It is also not constructible with arbitrary state, so
/// `userEnabled == false` (R24/AC15) cannot be expressed with the framework type at all. This
/// mirror is what makes the decision logic testable without a device, a signed build, or a
/// registered domain.
public struct DomainSnapshot: Sendable, Equatable, Identifiable {
    /// SwiftUI list identity (SCR-0008's accounts and pinned-roots lists).
    public var id: DomainIdentifier { identifier }

    public let identifier: DomainIdentifier
    public let displayName: String
    /// "The domain is present, but disconnected from its extension. In this state, the user
    /// continues to be able to browse the domain's contents" (`NSFileProviderDomain.h`).
    public let isDisconnected: Bool
    /// The user's System Settings switch. `readonly` in the header — we can read it and we can
    /// never write it, which is the whole of why R24 answers it with copy (clause 24).
    public let userEnabled: Bool
    /// SCR-0014 R3 — reported in a diagnostics bundle and nowhere else. A hidden domain is
    /// registered and absent from the sidebar, which from a user's chair is indistinguishable
    /// from a domain that failed to register; the bundle is where that distinction lives.
    public let hidden: Bool
    /// SCR-0014 R3 — likewise. Every domain this product registers is replicated (SCR-0004 R4
    /// uses the replicated initialiser), so a `false` here means the system is describing
    /// something we did not create.
    public let replicated: Bool

    public init(
        identifier: DomainIdentifier,
        displayName: String,
        isDisconnected: Bool = false,
        userEnabled: Bool = true,
        hidden: Bool = false,
        replicated: Bool = true
    ) {
        self.identifier = identifier
        self.displayName = displayName
        self.isDisconnected = isDisconnected
        self.userEnabled = userEnabled
        self.hidden = hidden
        self.replicated = replicated
    }
}
