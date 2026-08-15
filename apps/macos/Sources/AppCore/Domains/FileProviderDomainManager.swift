import FileProvider
import Foundation

/// The real `NSFileProviderManager` implementation of the seam. Thin by design: no branching
/// lives here, because nothing here can be covered by `swift test`.
///
/// Everything that decides *what* to do is in `Reconciler`, `RepairPlanner` and
/// `DomainCoordinator`; this file only translates. What it cannot be tested for is listed on the
/// device checklist in `docs/plans/plan-SCR-0004.md`.
public struct FileProviderDomainManager: DomainManaging {
    /// R20 — testing mode is set at construction or not at all: "The system registers the
    /// domain's testing mode when you add the domain… You can't change the test mode after you
    /// add the domain."
    ///
    /// The assignment is inside `#if DEBUG`, so a Release build contains no such assignment and
    /// the property keeps its default of `[]` **by construction rather than by convention** —
    /// which is a claim the compiler enforces and AC12 can grep for, where "left at its default
    /// in any build that is not Debug" quantifies over configurations and cannot be asserted.
    private let useTestingMode: Bool

    public init(useTestingMode: Bool = true) {
        #if DEBUG
            self.useTestingMode = useTestingMode
        #else
            self.useTestingMode = false
        #endif
    }

    public func getDomains() async throws -> [DomainSnapshot] {
        let domains = try await NSFileProviderManager.domains()
        return domains.compactMap(DomainSnapshot.init(domain:))
    }

    public func add(identifier: DomainIdentifier, displayName: String) async throws {
        try await NSFileProviderManager.add(
            Self.makeDomain(
                identifier: identifier,
                displayName: displayName,
                useTestingMode: useTestingMode
            )
        )
    }

    /// The one place a domain object is built for `add`, so every property that can only be set
    /// before registration is set in one place rather than at a call site (R4, R20, SCR-0013 R22).
    ///
    /// Split out from `add` because none of what it decides is observable through
    /// `NSFileProviderManager`: `NSFileProviderDomain` is an immutable snapshot once registered,
    /// `addDomain` on a re-add updates "the display name and hidden state" and nothing else, and
    /// there is no manager setter for either of the two flags below. The object this returns is
    /// therefore the only thing a test can look at, and it is the same object `add` passes.
    static func makeDomain(
        identifier: DomainIdentifier,
        displayName: String,
        useTestingMode: Bool
    ) -> NSFileProviderDomain {
        // R4 — the replicated initialiser. The non-replicated
        // `pathRelativeToDocumentStorage` one is not used.
        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: identifier.rawValue),
            displayName: displayName
        )
        // SCR-0013 R22 — the search opt-in, which defaults to NO. Conformance to
        // `NSFileProviderSearching` alone is a silent no-op: the system simply never asks this
        // domain for results, and nothing in the API reports the omission. It has to be set here
        // because `add` will not update it later and the class is a snapshot once registered.
        if #available(macOS 26.0, *) {
            domain.supportsStringSearchRequest = SearchAvailability.isAvailableOnThisHost
        }
        #if DEBUG
            // Without `.alwaysEnabled` a freshly added domain on macOS waits on user approval in
            // System Settings and may report `userEnabled == NO`, which makes the device suite
            // flaky in a way that reads as a product bug.
            if useTestingMode { domain.testingModes = [.alwaysEnabled] }
        #endif
        return domain
    }

    public func removeDomain(
        _ identifier: DomainIdentifier,
        mode: DomainRemovalMode
    ) async throws -> URL? {
        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: identifier.rawValue),
            displayName: identifier.rawValue
        )
        return try await NSFileProviderManager.remove(domain, mode: mode.frameworkMode)
    }

    public func disconnect(_ identifier: DomainIdentifier, reason: String) async throws {
        guard let manager = try manager(for: identifier) else { return }
        // R22 — empty options is the non-temporary disconnection:
        // `DisconnectionOptions.temporary` is documented for "e.g. an update", where a
        // non-temporary one is "used in preparation of a log-out".
        try await manager.disconnect(reason: reason, options: [])
    }

    public func reconnect(_ identifier: DomainIdentifier) async throws {
        guard let manager = try manager(for: identifier) else { return }
        try await manager.reconnect()
    }

    // MARK: - SCR-0014

    /// SCR-0014 R16 — the documented non-destructive repair, tried before the composition.
    public func reimportItemsBelowRoot(_ identifier: DomainIdentifier) async throws {
        guard let manager = try manager(for: identifier) else { return }
        try await manager.reimportItems(below: .rootContainer)
    }

    public func waitForStabilization(_ identifier: DomainIdentifier) async throws {
        guard let manager = try manager(for: identifier) else { return }
        try await manager.waitForStabilization()
    }

    public func disconnectTemporarily(_ identifier: DomainIdentifier, reason: String) async throws {
        guard let manager = try manager(for: identifier) else { return }
        try await manager.disconnect(reason: reason, options: .temporary)
    }

    public func importDomain(
        identifier: DomainIdentifier,
        displayName: String,
        fromDirectoryAt url: URL
    ) async throws {
        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: identifier.rawValue),
            displayName: displayName
        )
        try await NSFileProviderManager.import(domain, fromDirectoryAt: url)
    }

    /// `NSFileProviderManager(for:)` returns `nil` for a domain the system does not know, which
    /// is a reachable state rather than a programming error — a repair row exists precisely
    /// because a domain can be missing. Treated as "nothing to disconnect".
    ///
    /// Module-internal rather than private because SCR-0008's `FileProviderProgressSource` needs
    /// the same manager to retain `globalProgress(for:)`, and two copies of "which domain value
    /// does `NSFileProviderManager(for:)` get" is where they would drift apart.
    func manager(for identifier: DomainIdentifier) throws -> NSFileProviderManager? {
        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: identifier.rawValue),
            displayName: identifier.rawValue
        )
        return NSFileProviderManager(for: domain)
    }
}

extension DomainRemovalMode {
    /// The only mapping to the framework enum in the product. There is no case here for
    /// `NSFileProviderManager.DomainRemovalMode`'s third case, which is what makes R14's ban
    /// structural.
    var frameworkMode: NSFileProviderManager.DomainRemovalMode {
        switch self {
        case .preserveDownloadedUserData: return .preserveDownloadedUserData
        case .preserveDirtyUserData: return .preserveDirtyUserData
        }
    }
}

extension DomainSnapshot {
    /// A snapshot of a framework domain. Returns `nil` for a domain whose identifier we could not
    /// have minted — another provider's, or one carrying a forbidden character — because those
    /// are not ours to reconcile against.
    public init?(domain: NSFileProviderDomain) {
        guard let identifier = DomainIdentifier(rawValue: domain.identifier.rawValue) else {
            return nil
        }
        self.init(
            identifier: identifier,
            displayName: domain.displayName,
            isDisconnected: domain.isDisconnected,
            userEnabled: domain.userEnabled,
            hidden: domain.isHidden,
            replicated: domain.isReplicated
        )
    }
}
