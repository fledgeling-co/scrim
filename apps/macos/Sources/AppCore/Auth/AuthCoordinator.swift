import Foundation

/// The attempt lifecycle: sign-in, repair and sign-out (spec R1–R9, R24, R25).
/// - Composition: none - built by `AppUI.AuthEnvironment`, per sign-in flow rather than once
///   per process. It holds no loop and no timer; it exists for the duration of an
///   authorization and is discarded, so a root constructing one at launch would be holding a
///   coordinator for a flow nobody has started.
public actor AuthCoordinator {
    /// Spec R2 — an absent or placeholder client id is a *named* state with a remedy, carried
    /// all the way from the bundle read to the screen. Holding the failed validation rather
    /// than a config means sign-in reports `.notConfigured`, never a generic failure.
    private let configuration: Result<OAuthClientConfig, AuthError>
    private let credentials: CredentialStore
    private let records: AccountRecordStore
    private let http: HTTPPerforming
    private let loopback: LoopbackListening
    private let browser: BrowserOpening
    private let clock: DateProviding
    private let broadcast: AuthStateBroadcasting
    private let random: RandomBytesProviding
    private let log: AuthLog

    private var activeSession: LoopbackSession?

    public init(
        configuration: Result<OAuthClientConfig, AuthError>,
        credentials: CredentialStore,
        records: AccountRecordStore,
        http: HTTPPerforming,
        loopback: LoopbackListening,
        browser: BrowserOpening,
        clock: DateProviding = SystemClock(),
        broadcast: AuthStateBroadcasting = RecordingAuthStateBroadcast(),
        random: RandomBytesProviding = SecureRandomBytes(),
        log: AuthLog
    ) {
        self.configuration = configuration
        self.credentials = credentials
        self.records = records
        self.http = http
        self.loopback = loopback
        self.browser = browser
        self.clock = clock
        self.broadcast = broadcast
        self.random = random
        self.log = log
    }

    /// A fresh sign-in. Every attempt generates its own verifier, state and port (spec R3, R8).
    @discardableResult
    public func signIn() async throws -> AccountRecord {
        try await authorize(expectedAccountID: nil)
    }

    /// Spec R24 — a repair reuses the same account identifier, replaces the credential item in
    /// place, clears `needsReauthorization`, and publishes the cleared state.
    @discardableResult
    public func repair(account: String) async throws -> AccountRecord {
        try await authorize(expectedAccountID: account)
    }

    /// Spec R8 — cancelling releases the port; the next attempt binds a new one.
    public func cancelSignIn() {
        activeSession?.cancel()
        activeSession = nil
    }

    private func authorize(expectedAccountID: String?) async throws -> AccountRecord {
        let config = try configuration.get()

        let session = try await loopback.start()
        activeSession = session
        defer {
            session.cancel()
            activeSession = nil
        }

        let attempt = AuthorizationAttempt(
            config: config,
            verifier: PKCE.makeVerifier(random: random),
            state: PKCE.makeState(random: random),
            redirectURI: session.redirectURI
        )
        let url = try attempt.authorizationURL()
        browser.open(url)
        log.info("opened the default browser for sign-in")

        let items = try await session.waitForRedirect(timeout: config.authorizationTimeout)
        // Spec R6 — the state check happens before anything else, so a mismatched attempt
        // never reaches the token endpoint.
        let callback = try AuthorizationCallback.parse(queryItems: items, expectedState: attempt.state)

        let response: TokenResponse
        do {
            response = try await TokenEndpointClient(config: config, http: http).exchange(
                code: callback.code,
                verifier: attempt.verifier,
                redirectURI: attempt.redirectURI
            )
        } catch {
            log.error("token endpoint exchange failed: \(error)")
            throw error
        }
        let identity = try AccountIdentity.fromIDToken(response.idToken)

        if let expectedAccountID, expectedAccountID != identity.accountID {
            log.error("repair signed in as a different account; the stored credential is untouched")
            throw AuthError.accountMismatch(expected: expectedAccountID)
        }

        guard let refreshToken = response.refreshToken else {
            // "Always returned for installed applications" (claude-local.md §5.1) — a response
            // without one cannot survive a restart, so it is not stored as if it could.
            throw AuthError.malformedTokenResponse
        }

        try credentials.save(
            StoredCredential(
                accountID: identity.accountID,
                refreshToken: refreshToken,
                accessToken: response.accessToken,
                accessTokenExpiry: clock.now().addingTimeInterval(response.expiresIn)
            )
        )

        var record = try records.record(for: identity.accountID)
            ?? AccountRecord(
                accountID: identity.accountID,
                email: identity.email,
                // SCR-0004 R2 — minted once, at first sign-in, and never again for this account.
                // A signed-out account keeps its record (and so its identifier), so signing back
                // in reconnects the same domain rather than creating a second sidebar entry.
                domainIdentifier: DomainIdentifier.mint()
            )
        record.email = identity.email.isEmpty ? record.email : identity.email
        record.connectionState = .connected
        record.lastErrorClass = .none
        record.connectionEndedAt = nil
        try records.upsert(record)
        // The upsert above deliberately cannot clear a reauthorization latch — otherwise any
        // routine re-statement of the record from a stale snapshot would silently unlatch an
        // account whose refresh token is dead. This is the one place that has earned the clear:
        // new credentials were stored a few lines up, so the fact the latch recorded is no longer
        // true.
        try records.clearReauthorization(account: identity.accountID)

        // Spec R24 — the same signal a domain owner (SCR-0004) resumes sync from.
        broadcast.post(.repaired)
        log.notice("account \(identity.accountID) connected")
        return record
    }

    /// Spec R25, **as amended by SCR-0004 clause 16a** — revoke, delete the credential, then mark
    /// the record signed out. A failed revocation still deletes the local credential and never
    /// blocks sign-out.
    ///
    /// R25 originally cleared the account record here, and this feature shipped that way. It is
    /// wrong once domains exist, and in two directions at once: deleting the row while the domain
    /// is registered makes it an orphan under SCR-0004 clause 8, and deleting both the row and the
    /// domain erases the "signed out · local files kept" row that `settings-accounts.html` and
    /// `menubar-accounts.html` both draw. Deregistering while keeping the row is worse still —
    /// clause 8's first arm would re-add the domain on *every launch*.
    ///
    /// So the credential teardown is unchanged and the row survives with
    /// `connectionState == .signedOut`. Removing an account, which does delete the record, is
    /// SCR-0004's removal sequence and not this method.
    ///
    /// The caller (`DomainCoordinator.signOut`) disconnects the domain before this runs.
    public func signOut(account: String) async throws {
        let config = try? configuration.get()
        if let config, let credential = try credentials.load(account: account) {
            do {
                try await TokenEndpointClient(config: config, http: http)
                    .revoke(refreshToken: credential.refreshToken)
            } catch {
                log.error("revocation failed; deleting the local credential anyway", error: error)
            }
        }
        try credentials.delete(account: account)
        if var record = try records.record(for: account) {
            record.connectionState = .signedOut
            record.lastErrorClass = .none
            // `connectionEndedAt` is left alone: it carries R27's "Google ended the connection
            // 2 hours ago", and a sign-out the user asked for is not that.
            try records.upsert(record)
        }
        broadcast.post(.signedOut)
        log.notice("account \(account) signed out")
    }
}
