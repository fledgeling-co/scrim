import Foundation
import Observation

/// What the hand-off screen is showing (spec R26 — the states `onboarding-connect.html` draws).
public enum SignInPhase: Sendable, Equatable {
    case idle
    /// "waiting for the browser" — the attempt is live and the browser has the page.
    case waitingForBrowser
    case connected
    /// The attempt ended without a redirect, or the redirect was rejected.
    case failed(AuthErrorClass)
}

/// Spec R29 — connected-account state, `needsReauthorization` and the last error class,
/// published as observable state for SCR-0008 to render. This feature does not draw the menu
/// bar; it only makes the facts observable.
@MainActor
@Observable
public final class AuthState {
    public private(set) var accounts: [AccountRecord] = []
    public private(set) var phase: SignInPhase = .idle

    private let records: AccountRecordStore

    public init(records: AccountRecordStore) {
        self.records = records
    }

    public var connectedAccount: AccountRecord? {
        accounts.first { $0.connectionState == .connected }
    }

    /// Spec R23 — answered from the account record, with no network round trip.
    public var needsReauthorization: Bool {
        accounts.contains { $0.needsReauthorization }
    }

    public var accountNeedingRepair: AccountRecord? {
        accounts.first { $0.needsReauthorization }
    }

    public var lastErrorClass: AuthErrorClass {
        accounts.first { $0.lastErrorClass != .none }?.lastErrorClass ?? .none
    }

    /// Re-reads the shared record store. Called on launch and whenever the R22 Darwin
    /// notification fires — the notification carries no payload by design.
    public func reload() {
        accounts = (try? records.allRecords()) ?? []
        if phase != .waitingForBrowser {
            phase = connectedAccount == nil ? .idle : .connected
        }
    }

    public func setPhase(_ phase: SignInPhase) {
        self.phase = phase
    }
}
