import Foundation

/// The host's two framework calls on its own behalf, behind a protocol so every acceptance
/// criterion runs under `swift test` with no extension and no signing (clause 26).
///
/// Pause is `disconnect(reason:options:)` and Resume is `reconnect()` — host → system, needing no
/// running extension, and **nowhere else, no custom XPC command** (clause 9, SCR-0004 clause 22).
/// An earlier draft routed both over XPC, which made the extension-not-running path the way you
/// *fail to pause*.
// `DomainManaging` is SCR-0004's (`Domains/DomainManaging.swift`) — the canonical framework seam
// for the whole app. SCR-0008 originally declared its own three-method version with `String`
// identifiers; both landed in `AppCore` from parallel builds and the compiler reported
// `'DomainManaging' is ambiguous for type lookup`. SCR-0004's is a strict superset (it adds `add`
// and `removeDomain`) and its identifiers are the validated `DomainIdentifier` rather than a raw
// string, so this file uses it and declares nothing of its own.

/// The reason string Finder itself displays (clause 9, `menubar-popover-paused.html`). It is
/// user-facing copy shown by another app's UI, which is why it is a stated constant rather than a
/// log line.
public enum PauseReason {
    public static let userInitiated = "Paused by you in Scrim"
}

public enum PauseAction: String, Sendable, Equatable {
    case pause
    case resume
}

/// What happened to one domain. There is deliberately no boolean anywhere in this file.
public struct DomainOutcome: Equatable, Sendable, Identifiable {
    public let domainID: String
    public let displayName: String
    public let succeeded: Bool
    public let failureDescription: String?

    public var id: String { domainID }

    public init(
        domainID: String,
        displayName: String,
        succeeded: Bool,
        failureDescription: String? = nil
    ) {
        self.domainID = domainID
        self.displayName = displayName
        self.succeeded = succeeded
        self.failureDescription = failureDescription
    }
}

/// Clause 10 — pause and resume are per-domain operations with per-domain outcomes, and a mixed
/// outcome is never collapsed into a boolean. A partial pause is a **fault** state, not a paused
/// one: the status item resolves to `error` through clause 4's precedence, because the domains that
/// did not disconnect are still running.
public struct PauseOutcome: Equatable, Sendable {
    public let action: PauseAction
    public let outcomes: [DomainOutcome]
    /// Domains skipped because they were not eligible (clause 9). Named so the popover can say why
    /// nothing happened to them rather than reporting a failure.
    public let skipped: [DomainOutcome]
    /// The domain list itself could not be read, so nothing was attempted. Distinguished from "no
    /// domains" because a Pause that silently does nothing is the worst of the three outcomes.
    public let couldNotListDomains: Bool

    public init(
        action: PauseAction,
        outcomes: [DomainOutcome],
        skipped: [DomainOutcome] = [],
        couldNotListDomains: Bool = false
    ) {
        self.action = action
        self.outcomes = outcomes
        self.skipped = skipped
        self.couldNotListDomains = couldNotListDomains
    }

    public var failures: [DomainOutcome] { outcomes.filter { !$0.succeeded } }
    public var isPartial: Bool { !failures.isEmpty && failures.count < outcomes.count }
    public var isCompleteFailure: Bool { !outcomes.isEmpty && failures.count == outcomes.count }

    /// The domains a retry targets — the failures and nothing else (AC6).
    public var retryTargets: [String] { failures.map(\.domainID) }

    /// For a failed pause these are the domains **still running**; for a failed resume they are the
    /// domains still stopped. Either way, the ones the user has to be told about by name.
    public var affectedDomainNames: [String] { failures.map(\.displayName) }
}

/// Clause 9 and clause 10, in one place.
/// - Composition: none - built by `MenuBarModel`, which owns the menu bar's whole object graph
///   and is itself constructed by the host root. Pausing is a property of that surface rather
///   than of the process.
public actor PauseController {
    private let manager: DomainManaging
    private let reason: String

    public init(manager: DomainManaging, reason: String = PauseReason.userInitiated) {
        self.manager = manager
        self.reason = reason
    }

    /// Eligible = the account's connection state is not `signed-out` **and** the freshly fetched
    /// domain has `userEnabled == YES`.
    ///
    /// Both exclusions come from SCR-0004: clause 16a leaves a signed-out account registered and
    /// disconnected, so reconnecting it wakes a token-less extension into the authentication-failing
    /// state clause 16's ordering exists to avoid; clause 24 forbids `reconnect` on a domain the
    /// user disabled in System Settings, which we cannot write anyway. A global resume over every
    /// registered domain is the natural implementation and it is the wrong one.
    public static func isEligible(
        domain: DomainSnapshot,
        connectionState: AccountConnectionState?
    ) -> Bool {
        connectionState != .signedOut && domain.userEnabled
    }

    public func pause(accounts: [AccountRecord]) async -> PauseOutcome {
        await run(.pause, accounts: accounts, limitedTo: nil)
    }

    public func resume(accounts: [AccountRecord]) async -> PauseOutcome {
        await run(.resume, accounts: accounts, limitedTo: nil)
    }

    /// AC6 — the retry a partial outcome offers targets only the domains that failed.
    public func retry(
        _ action: PauseAction,
        domainIDs: [String],
        accounts: [AccountRecord]
    ) async -> PauseOutcome {
        await run(action, accounts: accounts, limitedTo: Set(domainIDs))
    }

    private func run(
        _ action: PauseAction,
        accounts: [AccountRecord],
        limitedTo subset: Set<String>?
    ) async -> PauseOutcome {
        let domains: [DomainSnapshot]
        do {
            domains = try await manager.getDomains()
        } catch {
            // Reported rather than swallowed: a Pause that quietly does nothing is worse than one
            // that says it could not read the domain list.
            return PauseOutcome(action: action, outcomes: [], couldNotListDomains: true)
        }

        let links = AccountDomainMatching.match(accounts: accounts, domains: domains)
        var outcomes: [DomainOutcome] = []
        var skipped: [DomainOutcome] = []

        for domain in domains {
            if let subset, !subset.contains(domain.identifier.rawValue) { continue }
            let state = links.connectionState(forDomain: domain.identifier)
            guard PauseController.isEligible(domain: domain, connectionState: state) else {
                skipped.append(
                    DomainOutcome(
                        domainID: domain.identifier.rawValue,
                        displayName: domain.displayName,
                        succeeded: false,
                        failureDescription: nil
                    )
                )
                continue
            }
            do {
                switch action {
                case .pause:
                    try await manager.disconnect(domain.identifier, reason: reason)
                case .resume:
                    try await manager.reconnect(domain.identifier)
                }
                outcomes.append(
                    DomainOutcome(
                        domainID: domain.identifier.rawValue,
                        displayName: domain.displayName,
                        succeeded: true
                    )
                )
            } catch {
                outcomes.append(
                    DomainOutcome(
                        domainID: domain.identifier.rawValue,
                        displayName: domain.displayName,
                        succeeded: false,
                        failureDescription: String(describing: error)
                    )
                )
            }
        }

        return PauseOutcome(action: action, outcomes: outcomes, skipped: skipped)
    }
}
