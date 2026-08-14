import Foundation

/// R6–R9, R16, R16a, R21, R22 — the host-side owner of the domain lifecycle.
///
/// - Composition: host
///
/// It holds no domain list of its own (R11: neither process's in-memory list is authoritative)
/// and makes no decisions of its own either — `Reconciler` and `RepairPlanner` do that, purely,
/// and this applies what they returned. What is genuinely here is the *ordering* and the failure
/// bookkeeping, which is where the feature's worst state lives.
public actor DomainCoordinator {
    private let manager: DomainManaging
    private let records: AccountRecordStore
    private let credentials: CredentialStore
    private let purge: DomainPurging
    private let log: AuthLog

    public init(
        manager: DomainManaging,
        records: AccountRecordStore,
        credentials: CredentialStore,
        purge: DomainPurging,
        log: AuthLog
    ) {
        self.manager = manager
        self.records = records
        self.credentials = credentials
        self.purge = purge
        self.log = log
    }

    // MARK: - Registration and reconciliation

    /// R6 — registration after a sign-in. Exactly one `add`, after OAuth has completed and the
    /// refresh token is readable from the shared Keychain group.
    public func registerDomain(for accountID: String) async throws {
        guard let record = try records.record(for: accountID) else { return }
        try await add(record: record)
    }

    /// R7/R8 — the launch pass: read what is registered, reconcile against the account list, then
    /// apply. It never calls `add` unconditionally.
    ///
    /// **One account's failure never stops another's.** R10 and R22 both turn on per-account
    /// isolation, and a loop that rethrows on the first failed `add` would leave a second account
    /// unregistered because the first one's registration hit a transient error — the two accounts
    /// would then be as coupled as the "current account" this product refuses to have. A failure
    /// is logged and the account keeps no domain, which is exactly the state the Settings repair
    /// row renders (R23).
    @discardableResult
    public func reconcileOnLaunch() async throws -> [DomainAction] {
        let domains = try await manager.getDomains()
        let accounts = try records.allRecords().map(AccountSnapshot.init(record:))
        let actions = Reconciler.reconcile(accounts: accounts, domains: domains)
        for action in actions {
            do {
                try await apply(action, accounts: accounts)
            } catch {
                log.error("launch reconciliation could not apply \(action)", error: error)
            }
        }
        return actions
    }

    private func apply(_ action: DomainAction, accounts: [AccountSnapshot]) async throws {
        switch action {
        case let .add(identifier, displayName), let .updateDisplayName(identifier, displayName):
            guard let account = accounts.first(where: { $0.domainIdentifier == identifier }) else {
                return
            }
            guard var record = try records.record(for: account.accountID) else { return }
            record.domainIdentifier = identifier
            try await add(record: record, displayName: displayName)
        case .leaveAlone, .orphan:
            // R24/R16a/R21c and the matched case: the correct response is no framework call.
            // Orphans and interrupted removals are surfaced as repair rows (R21) and acted on by
            // the user, never silently by a launch pass.
            return
        }
    }

    /// R9 — `add` failing with `NSFileWriteFileExistsError` is a recoverable state, not a crash
    /// and not a user-facing error. The account row is retained and marked so the repair row in
    /// Settings can offer clause 21b's remove-then-add.
    private func add(record: AccountRecord, displayName: String? = nil) async throws {
        var record = record
        do {
            try await manager.add(
                identifier: record.domainIdentifier,
                displayName: displayName ?? record.email
            )
            if record.domainState != .healthy {
                record.domainState = .healthy
                try records.upsert(record)
            }
        } catch let error as NSError where error.isFileExists {
            log.error("the domain's replication directory already exists; offering repair")
            record.domainState = .unregisterable
            try records.upsert(record)
        }
    }

    // MARK: - Sign-out (R16a)

    /// R16a — **sign-out is not removal.** The domain stays registered and browsable, the account
    /// record stays with `connectionState == .signedOut`, and nothing is purged.
    ///
    /// The disconnection is non-temporary: `DisconnectionOptions.temporary` is documented for
    /// "e.g. an update", where a non-temporary one is "used in preparation of a log-out".
    /// Credential teardown is `AuthCoordinator.signOut`'s and runs after this.
    public func disconnectForSignOut(accountID: String) async throws {
        guard let record = try records.record(for: accountID) else { return }
        try await manager.disconnect(record.domainIdentifier, reason: "signed out")
    }

    /// R16a — signing back in restores the credential in place and reconnects the same domain.
    public func reconnectAfterSignIn(accountID: String) async throws {
        guard let record = try records.record(for: accountID) else { return }
        try await manager.reconnect(record.domainIdentifier)
    }

    // MARK: - Removal (R16, R21c)

    public struct RemovalOutcome: Sendable, Equatable {
        /// R17 — surfaced as "Reveal in Finder" when non-`nil`. `nil` is a normal outcome: the
        /// parameter is `_Nullable_result` in the header.
        public let preservedLocation: URL?
    }

    /// R16 — removes an account, in the one order that does not strand it.
    ///
    /// A failure at any step leaves the account row present and marked as needing repair, with
    /// the step reached recorded, rather than half-deleted.
    @discardableResult
    public func removeAccount(
        accountID: String,
        mode: DomainRemovalMode
    ) async throws -> RemovalOutcome {
        guard let record = try records.record(for: accountID) else {
            return RemovalOutcome(preservedLocation: nil)
        }
        return try await runRemoval(
            record: record,
            steps: RemovalSequence.steps,
            mode: mode
        )
    }

    /// R21c — finishes an interrupted removal by running **only the remaining suffix**.
    ///
    /// Not remove-and-re-add: if `removeDomain` already succeeded and the Keychain delete failed,
    /// restarting would `add` a domain whose refresh token is still present — exactly the
    /// authentication-failing extension clause 16's ordering exists to prevent.
    @discardableResult
    public func resumeRemoval(
        accountID: String,
        mode: DomainRemovalMode = .preserveDownloadedUserData
    ) async throws -> RemovalOutcome {
        guard let record = try records.record(for: accountID) else {
            return RemovalOutcome(preservedLocation: nil)
        }
        guard case let .removalInterrupted(lastCompleted) = record.domainState else {
            return RemovalOutcome(preservedLocation: nil)
        }
        return try await runRemoval(
            record: record,
            steps: RemovalSequence.remainingSteps(after: lastCompleted),
            mode: mode
        )
    }

    private func runRemoval(
        record: AccountRecord,
        steps: [RemovalStep],
        mode: DomainRemovalMode
    ) async throws -> RemovalOutcome {
        let identifier = record.domainIdentifier
        var preservedLocation: URL?
        var lastCompleted = RemovalSequence.stepPreceding(steps.first ?? .tombstone)

        for step in steps {
            do {
                switch step {
                case .tombstone:
                    // R4a — before `removeDomain`, so the tombstone covers the whole teardown
                    // window. `removeDomain` returning does not mean the extension process has
                    // exited, and a late write from a dying instance would otherwise resurrect
                    // the rows the purge is about to delete.
                    try purge.purgeDomain(identifier.rawValue)
                case .disconnect:
                    try await manager.disconnect(identifier, reason: "account removed")
                case .removeDomain:
                    preservedLocation = try await manager.removeDomain(identifier, mode: mode)
                case .deleteCredential:
                    try credentials.delete(account: record.accountID)
                case .purgeStore:
                    try purge.purgeDomain(identifier.rawValue)
                case .deleteAccountRecord:
                    try records.delete(account: record.accountID)
                }
                lastCompleted = step
            } catch {
                log.error("account removal stopped at \(step.rawValue)", error: error)
                var marked = record
                marked.domainState = .removalInterrupted(lastCompletedStep: lastCompleted)
                try records.upsert(marked)
                throw error
            }
        }
        return RemovalOutcome(preservedLocation: preservedLocation)
    }

    // MARK: - Repair (R21)

    /// R21 — runs the repair for one broken state. **Three states, three actions, and they do not
    /// share a button**: an orphan is a domain without an account, the FileExists case is an
    /// account without a domain, and an interrupted removal is neither.
    public func runRepair(_ situation: RepairSituation) async throws {
        switch RepairPlanner.plan(for: situation) {
        case let .removeOrphan(identifier):
            // 21a — remove, purge, and **no re-add**. Re-adding an orphan recreates a sidebar
            // entry with no account behind it: still an orphan, plus a second replica directory.
            // The purge is not optional either — an orphan removed without it leaves the same
            // 100,000-row corpse clause 16 exists to prevent.
            _ = try await manager.removeDomain(identifier, mode: .preserveDownloadedUserData)
            try purge.purgeDomain(identifier.rawValue)
        case let .removeThenAdd(identifier, displayName):
            _ = try await manager.removeDomain(identifier, mode: .preserveDownloadedUserData)
            try await manager.add(identifier: identifier, displayName: displayName)
            if let account = try records.allRecords()
                .first(where: { $0.domainIdentifier == identifier })
            {
                var healed = account
                healed.domainState = .healthy
                try records.upsert(healed)
            }
        case let .resumeRemoval(identifier, _):
            guard
                let account = try records.allRecords()
                    .first(where: { $0.domainIdentifier == identifier })
            else { return }
            _ = try await resumeRemoval(accountID: account.accountID)
        }
    }
}

extension NSError {
    /// R9 — the leftover-replication-directory case. "If that location already exists on disk
    /// this call will fail with the code `NSFileWriteFileExistsError`."
    var isFileExists: Bool {
        domain == NSCocoaErrorDomain && code == NSFileWriteFileExistsError
    }
}
