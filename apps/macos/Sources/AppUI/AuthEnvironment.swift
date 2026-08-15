import AppCore
import Foundation
import SwiftUI

/// The composition root for the auth surface.
///
/// It lives in `AppUI` rather than `AppMain` so `swift build` compiles it — a wiring mistake
/// in a file only Xcode ever builds would ship outside the gate.
@MainActor
@Observable
public final class AuthEnvironment {
    public let state: AuthState
    public let clientIDValidation: Result<String, AuthError>

    private let coordinator: AuthCoordinator
    /// SCR-0020 R5 — what happens after a successful sign-in or repair, which is *not* this
    /// type's business: the record is written by `AuthCoordinator`, and registering a Finder
    /// location for it is `DomainCoordinator`'s. This is the seam between them, so `AppUI` stays
    /// free of `NSFileProviderManager` and the composition root stays the only place that knows
    /// both halves exist.
    private let onSignedIn: @Sendable (AccountRecord) async -> Void
    private var attempt: Task<Void, Never>?

    /// `records` has **no default**, deliberately.
    ///
    /// It used to default to `InMemoryAccountRecordStore()`, and that default is the whole of
    /// SCR-0020's defect wearing the costume of a convenience: `App.swift` took it, so the app
    /// compiled, ran, signed in, showed a connected account and forgot it at quit — and the File
    /// Provider extension, a separate process, could never see the account at all. The type stays
    /// (it is the right double for the tests that use it) and is dangerous only as a default.
    public init(
        bundle: Bundle = .main,
        credentials: CredentialStore = KeychainCredentialStore(),
        records: AccountRecordStore,
        http: HTTPPerforming = URLSessionHTTPClient(),
        loopback: LoopbackListening = NetworkLoopbackListener(),
        browser: BrowserOpening = SystemBrowser(),
        broadcast: AuthStateBroadcasting = DarwinAuthStateBroadcast(),
        log: AuthLog = AuthLog(sink: OSLogSink()),
        onSignedIn: @escaping @Sendable (AccountRecord) async -> Void = { _ in }
    ) {
        // Spec R2 — an absent or unsubstituted client id becomes a named state here, once,
        // and is carried to the screen as a remedy rather than a generic failure.
        let validation = ClientID.fromBundle(bundle)
        let clientSecret = ClientID.secretFromBundle(bundle)
        self.clientIDValidation = validation
        self.onSignedIn = onSignedIn
        self.state = AuthState(records: records)
        self.coordinator = AuthCoordinator(
            configuration: validation.map { OAuthClientConfig(clientID: $0, clientSecret: clientSecret) },
            credentials: credentials,
            records: records,
            http: http,
            loopback: loopback,
            browser: browser,
            broadcast: broadcast,
            log: log
        )
        state.reload()
    }

    public var notConfiguredRemedy: String? {
        guard case .failure(.notConfigured(let remedy)) = clientIDValidation else { return nil }
        return remedy
    }

    /// R26 — the hand-off. The screen shows "waiting for the browser" for as long as the
    /// attempt is live, and the failure state when it ends without a redirect.
    ///
    /// SCR-0020 R5 — a successful attempt then adds the Finder location. It runs after
    /// `state.reload()` and before the phase moves to `.connected`, so the surface never reports
    /// a connected account whose domain registration has not been attempted.
    public func startSignIn() {
        attempt?.cancel()
        state.setPhase(.waitingForBrowser)
        attempt = Task { [coordinator, state, onSignedIn] in
            do {
                let record = try await coordinator.signIn()
                state.reload()
                await onSignedIn(record)
                state.setPhase(.connected)
            } catch let error as AuthError {
                state.setPhase(.failed(error.errorClass))
            } catch {
                state.setPhase(.failed(.transient))
            }
        }
    }

    /// R24 — repair reuses the account identifier and clears the latch.
    ///
    /// It registers the domain too: a repair is how an account whose `add` failed on a leftover
    /// replication directory gets back to a Finder location, and reconciliation is idempotent.
    public func startRepair(account: String) {
        attempt?.cancel()
        state.setPhase(.waitingForBrowser)
        attempt = Task { [coordinator, state, onSignedIn] in
            do {
                let record = try await coordinator.repair(account: account)
                state.reload()
                await onSignedIn(record)
                state.setPhase(.connected)
            } catch let error as AuthError {
                state.setPhase(.failed(error.errorClass))
            } catch {
                state.setPhase(.failed(.transient))
            }
        }
    }

    public func cancelSignIn() {
        attempt?.cancel()
        attempt = nil
        Task { [coordinator, state] in
            await coordinator.cancelSignIn()
            state.setPhase(.idle)
        }
    }

    /// Re-reads the shared account records — what the R22 Darwin notification asks every
    /// process to do, since the notification itself carries no payload.
    public func reload() {
        state.reload()
    }
}

/// The single auth surface: the repair screen when an account is latched, the hand-off screen
/// otherwise.
public struct AuthSurface: View {
    private let environment: AuthEnvironment

    public init(environment: AuthEnvironment) {
        self.environment = environment
    }

    public var body: some View {
        if let account = environment.state.accountNeedingRepair {
            AuthRepairView(
                account: account,
                onSignIn: { environment.startRepair(account: account.accountID) }
            )
        } else {
            ConnectAccountView(
                phase: environment.state.phase,
                notConfiguredRemedy: environment.notConfiguredRemedy,
                onOpenAgain: { environment.startSignIn() },
                onCancel: { environment.cancelSignIn() }
            )
        }
    }
}
