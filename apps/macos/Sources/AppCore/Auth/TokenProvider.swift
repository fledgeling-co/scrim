import Foundation

/// The access-token lifecycle (spec R17–R23).
///
/// Deliberately stateless: every fact it needs lives in the `CredentialStore` (secret) or the
/// `AccountRecordStore` (non-secret), both of which the File Provider extension will read in
/// its own process. Holding a cached token here would make the in-process answer diverge from
/// the cross-process one, and would let A11's losing caller pick up an in-memory result
/// instead of re-reading the store.
public struct TokenProvider: Sendable {
    private let config: OAuthClientConfig
    private let credentials: CredentialStore
    private let records: AccountRecordStore
    private let endpoint: TokenEndpointClient
    private let refreshLock: RefreshLocking
    private let clock: DateProviding
    private let sleeper: Sleeping
    private let jitter: JitterSource
    private let broadcast: AuthStateBroadcasting
    private let log: AuthLog

    public init(
        config: OAuthClientConfig,
        credentials: CredentialStore,
        records: AccountRecordStore,
        endpoint: TokenEndpointClient,
        refreshLock: RefreshLocking,
        clock: DateProviding = SystemClock(),
        sleeper: Sleeping = TaskSleeper(),
        jitter: JitterSource = SystemJitter(),
        broadcast: AuthStateBroadcasting = RecordingAuthStateBroadcast(),
        log: AuthLog
    ) {
        self.config = config
        self.credentials = credentials
        self.records = records
        self.endpoint = endpoint
        self.refreshLock = refreshLock
        self.clock = clock
        self.sleeper = sleeper
        self.jitter = jitter
        self.broadcast = broadcast
        self.log = log
    }

    private var backoff: Backoff { Backoff(base: config.backoffBase, cap: config.backoffCap) }

    /// Spec R17 — a valid cached token is reused; a missing, expired or nearly-expired one is
    /// refreshed under the cross-process lock.
    ///
    /// `forcingRefresh` is how a caller says "the token you last gave me is dead", which is a fact
    /// only the caller can know: this provider decides validity from time plus a skew, and a token
    /// Google has revoked early still looks valid by that measure. SCR-0012 R6 needs it — a
    /// thumbnail that 401s must retry with a *different* token, and without this it re-presented
    /// the same one until it expired naturally.
    ///
    /// It does **not** simply skip the cache, because that would break R18's single flight: two
    /// processes both told their token was dead would both refresh. It skips the pre-lock fast path
    /// only, and after taking the lock it re-reads and compares. If someone else refreshed while we
    /// waited, their token is by definition not the one we were told was dead, so it is returned;
    /// if the stored token is still the same one, we refresh. A forced refresh therefore costs at
    /// most one network call per account no matter how many callers ask at once.
    public func validAccessToken(
        for account: String,
        forcingRefresh: Bool = false
    ) async throws -> AccessToken {
        // Spec R22/R23 — the latch is checked before anything can reach the network, so a
        // terminal failure genuinely stops retrying rather than merely reporting.
        if try records.record(for: account)?.needsReauthorization == true {
            throw AuthError.needsReauthorization
        }

        guard let credential = try credentials.load(account: account) else {
            throw AuthError.noStoredCredential
        }
        if !forcingRefresh, let token = credential.accessToken,
            credential.isAccessTokenValid(at: clock.now(), skew: config.refreshSkew) {
            return token
        }
        // What the caller is holding, so the post-lock re-read can tell "someone else refreshed"
        // from "nobody has".
        let rejected = forcingRefresh ? credential.accessToken : nil

        // Spec R18 — wait for whoever is refreshing rather than issuing a second request.
        let handle = try await refreshLock.acquire(account: account)
        defer { handle.release() }

        // Spec R18/A11 — re-read after taking the lock. The winner's token arrives this way,
        // never through shared in-memory state.
        guard let current = try credentials.load(account: account) else {
            throw AuthError.noStoredCredential
        }
        if let token = current.accessToken,
            current.isAccessTokenValid(at: clock.now(), skew: config.refreshSkew),
            token != rejected {
            return token
        }
        if try records.record(for: account)?.needsReauthorization == true {
            throw AuthError.needsReauthorization
        }

        return try await refreshHoldingLock(credential: current)
    }

    private func refreshHoldingLock(credential: StoredCredential) async throws -> AccessToken {
        var attempt = 0
        while true {
            do {
                let response = try await endpoint.refresh(refreshToken: credential.refreshToken)
                // Spec R19 — write the new access token and expiry back, preserving the
                // existing refresh token when the response omits one.
                let updated = credential
                    .replacingRefreshToken(response.refreshToken)
                    .replacingAccessToken(
                        response.accessToken,
                        expiry: clock.now().addingTimeInterval(response.expiresIn)
                    )
                try credentials.save(updated)
                try clearTransientError(account: credential.accountID)
                log.info("refreshed access token for account \(credential.accountID)")
                return response.accessToken
            } catch let error as AuthError {
                switch error {
                case .terminal(let reason):
                    try latchNeedsReauthorization(account: credential.accountID, reason: reason)
                    throw error
                case .transient:
                    // Spec R21 — never a sign-out, and the account state is untouched.
                    guard attempt + 1 < config.maxRefreshAttempts else {
                        log.error("giving up on transient refresh failure after \(attempt + 1) attempts", error: error)
                        throw error
                    }
                    let delay = backoff.delay(forAttempt: attempt, jitter: jitter)
                    log.notice("transient refresh failure, retrying in \(delay)s")
                    try await sleeper.sleep(delay)
                    attempt += 1
                default:
                    throw error
                }
            }
        }
    }

    /// Spec R22 — latch, publish to both processes, stop refreshing until a repair completes.
    public func latchNeedsReauthorization(account: String, reason: TerminalTokenError) throws {
        var record =
            try records.record(for: account)
            ?? AccountRecord(
                accountID: account,
                email: "",
                // SCR-0004 R2 — every account record carries a domain identifier, including one
                // created by this defensive path. Minting rather than leaving it blank keeps
                // reconciliation total: an account row with no identifier could not be matched
                // against a registered domain in either direction.
                domainIdentifier: DomainIdentifier.mint()
            )
        record.connectionState = .needsReauthorization
        record.lastErrorClass = .terminal
        if record.connectionEndedAt == nil { record.connectionEndedAt = clock.now() }
        // Reaches the store from either process. In the host this is an ordinary upsert; in the
        // extension `StoreAccountRecords` routes it to the one narrow UPDATE R22 permits, because
        // the extension is the only process that can learn a refresh token is dead while the host
        // is not running. Before that existed this threw `notWritableFromThisRole` and the fact was
        // lost: the broadcast below still fired, so the menu bar said "sign in again" while the
        // stored record said connected, and a relaunch showed a healthy account.
        try records.upsert(record)
        broadcast.post(.needsReauthorization)
        log.error("account \(account) needs reauthorization (\(reason.rawValue))")
    }

    private func clearTransientError(account: String) throws {
        guard var record = try records.record(for: account) else { return }
        guard record.lastErrorClass != .none || record.connectionState != .connected else { return }
        // A transient failure never moved the account out of `.connected` (R21), so this only
        // clears the error class it recorded on the way past.
        if record.connectionState == .connected {
            record.lastErrorClass = .none
            try records.upsert(record)
        }
    }
}
