import Foundation

/// R17 — everything the preflight needs, as a value.
///
/// Read fresh immediately before a rebuild and never cached: the whole point of the preflight is
/// that the state it describes is the state at the moment `removeDomain` runs, and R18's choice of
/// `.preserveDownloadedUserData` is only correct because these are all zero at that instant.
public struct RebuildPreflightFacts: Sendable, Equatable {
    public var isSignedOut: Bool
    public var transfersInFlight: Int
    public var pendingItems: Int
    /// Items carrying local modifications that have not reached Drive.
    public var unsyncedLocalChanges: Int

    public init(
        isSignedOut: Bool = false,
        transfersInFlight: Int = 0,
        pendingItems: Int = 0,
        unsyncedLocalChanges: Int = 0
    ) {
        self.isSignedOut = isSignedOut
        self.transfersInFlight = transfersInFlight
        self.pendingItems = pendingItems
        self.unsyncedLocalChanges = unsyncedLocalChanges
    }
}

/// R17 — which condition refused the rebuild, and how many items it covers.
///
/// A single `false` would satisfy "refuse", and it is the wrong shape: the spec's Risks say
/// users will reach for Rebuild as a generic fix for problems it cannot solve, so the refusal has
/// to name what is actually happening instead of reading as a failure of the button.
public enum RebuildRefusal: Sendable, Equatable {
    case signedOut
    case transfersInFlight(count: Int)
    case pendingItems(count: Int)
    case unsyncedLocalChanges(count: Int)
}

public enum RebuildPreflight {
    /// The order is deliberate and is the order the reasons matter in.
    ///
    /// Signed out first, because a signed-out account cannot re-add its domain afterwards and
    /// every other condition is then moot. Unsynced local changes last of the three counted ones,
    /// because it is the condition whose refusal a user is most likely to want to override and it
    /// should be the one they are told about when it is the only one left.
    public static func refusal(for facts: RebuildPreflightFacts) -> RebuildRefusal? {
        if facts.isSignedOut { return .signedOut }
        if facts.transfersInFlight > 0 {
            return .transfersInFlight(count: facts.transfersInFlight)
        }
        if facts.pendingItems > 0 { return .pendingItems(count: facts.pendingItems) }
        if facts.unsyncedLocalChanges > 0 {
            return .unsyncedLocalChanges(count: facts.unsyncedLocalChanges)
        }
        return nil
    }
}

/// R16(b), R21 — the durable record that a rebuild is in flight on this domain.
///
/// It exists for one window: between the marker being flushed and `removeDomain`'s completion
/// handler running, the user's downloaded files may already have been relocated and **no code can
/// know where**, because `preservedLocation` does not exist until that handler runs
/// (`NSFileProviderManager.h:239`). The marker is the only thing that survives a crash in that
/// window, and R21's no-URL branch is what the user gets because of it.
public struct RebuildMarker: Codable, Equatable, Sendable {
    public var domainIdentifier: DomainIdentifier
    public var accountID: String
    public var displayName: String
    public var startedAt: Date
    /// Written in step (f), the moment it exists and before any further step.
    public var preservedLocation: URL?

    public init(
        domainIdentifier: DomainIdentifier,
        accountID: String,
        displayName: String,
        startedAt: Date,
        preservedLocation: URL? = nil
    ) {
        self.domainIdentifier = domainIdentifier
        self.accountID = accountID
        self.displayName = displayName
        self.startedAt = startedAt
        self.preservedLocation = preservedLocation
    }
}

public protocol RebuildMarkerStoring: Sendable {
    func loadRebuildMarker() -> RebuildMarker?
    func saveRebuildMarker(_ marker: RebuildMarker) throws
    func clearRebuildMarker()
}

/// The App Group implementation. One file, flushed to the device on every write — see
/// `DurableJSONFile` for why an atomic rename alone is not enough here.
public struct SharedRebuildMarkerStore: RebuildMarkerStoring {
    public static let fileName = "rebuild-in-progress.json"

    private let file: DurableJSONFile<RebuildMarker>

    public init(directory: URL) {
        file = DurableJSONFile(url: directory.appendingPathComponent(Self.fileName))
    }

    public func loadRebuildMarker() -> RebuildMarker? { file.load() }
    public func saveRebuildMarker(_ marker: RebuildMarker) throws { try file.save(marker) }
    public func clearRebuildMarker() { file.clear() }
}

/// R21 — what a launch does about a marker it found. Neither case starts a fresh rebuild.
public enum RebuildRecovery: Sendable, Equatable {
    /// The crash landed after `removeDomain` returned. The directory is named, and the rebuild
    /// can resume at step (g).
    case resumable(RebuildMarker, preservedLocation: URL)
    /// The crash landed *inside* `removeDomain`, so the URL was never returned. Scrim can say
    /// that a rebuild was interrupted and which account and location it was on, and can open the
    /// directory macOS relocates preserved data into — but not a specific path, because there is
    /// none to know.
    case interruptedBeforeLocationKnown(RebuildMarker)
}

public enum RebuildRecoveryPlanner {
    public static func plan(for marker: RebuildMarker?) -> RebuildRecovery? {
        guard let marker else { return nil }
        guard let preserved = marker.preservedLocation else {
            return .interruptedBeforeLocationKnown(marker)
        }
        return .resumable(marker, preservedLocation: preserved)
    }
}

/// What a rebuild did.
public enum RebuildOutcome: Sendable, Equatable {
    case refused(RebuildRefusal)
    /// The documented non-destructive repair was enough. **No `removeDomain` ran**, nothing was
    /// relocated, and no marker was ever written.
    case resolvedByReimport
    /// The composition ran to completion. `preservedLocation` is `nil` when `removeDomain`
    /// preserved nothing, which is a normal outcome for a domain with no downloaded content.
    case rebuilt(preservedLocation: URL?)
    /// R20 — step (h) failed. The domain was re-added so Finder is not left without it, and the
    /// preserved directory is named for the user. Scrim deletes nothing.
    case importFailed(preservedLocation: URL, reason: String)
}

public enum RebuildError: Error, Equatable {
    /// Step (g) — `getDomains` still lists the domain after `removeDomain` returned. Continuing
    /// to `importDomain` here would fail `NSFileWriteFileExistsError` at best, and at worst
    /// import into a live domain.
    case domainStillRegisteredAfterRemoval(DomainIdentifier)
}

/// The one probe for "is the thing the user is complaining about still happening".
///
/// It is a seam because the condition cannot be manufactured under `swift test` — a domain whose
/// extension has genuinely lost its synchronisation state needs a device and a registered domain
/// (see the plan's boundary table). What *can* be tested here is that the answer is consulted at
/// all, and that a `false` stops the sequence before anything is relocated.
public protocol RebuildConditionProbing: Sendable {
    func inconsistencyPersists(for identifier: DomainIdentifier) async throws -> Bool
}

/// R16–R21 — "Rebuild this location…".
///
/// **The ordering is the feature.** Apple documents `reimportItems(below:)` as the repair for an
/// extension that has lost track of its synchronisation state; it relocates nothing, and on the
/// root item it rebuilds the domain's backing store. Remove-and-re-add is documented for the
/// case where the extension "is not interested in preserving the data cached on disk", and
/// `importDomain` is documented for data "previously managed without a file provider". So the
/// composition is ours, it is second, and it only runs when the documented call did not fix the
/// symptom. A user pressing a button labelled "Rebuild" gets the destructive path by default
/// unless the code enforces that order, and this type is where it is enforced.
/// - Composition: unreachable - nothing in `Sources/` constructs this. SCR-0014 built and
///   tested the rebuild and never wired it to the surface that would invoke it, so today it is
///   reachable only from `LocationRebuildTests`. Recorded in `ReachabilityTests.knownUnreachable`.
public actor LocationRebuild {
    private let manager: DomainManaging
    private let markers: RebuildMarkerStoring
    private let probe: RebuildConditionProbing
    private let log: AuthLog
    private let now: @Sendable () -> Date

    public init(
        manager: DomainManaging,
        markers: RebuildMarkerStoring,
        probe: RebuildConditionProbing,
        log: AuthLog,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.manager = manager
        self.markers = markers
        self.probe = probe
        self.log = log
        self.now = now
    }

    /// Runs the whole of R16, refusing per R17 and escalating only when the reimport did not
    /// resolve the condition.
    public func rebuild(
        identifier: DomainIdentifier,
        accountID: String,
        displayName: String,
        facts: RebuildPreflightFacts
    ) async throws -> RebuildOutcome {
        // (a) R17.
        if let refusal = RebuildPreflight.refusal(for: facts) {
            log.notice("rebuild refused for \(identifier): \(refusal)")
            return .refused(refusal)
        }

        // The documented non-destructive repair, first. `waitForStabilization` after it is what
        // makes the probe's answer meaningful rather than a read of a system still settling.
        try await manager.reimportItemsBelowRoot(identifier)
        try await manager.waitForStabilization(identifier)
        if try await probe.inconsistencyPersists(for: identifier) == false {
            log.notice("reimport resolved \(identifier); no removal was performed")
            return .resolvedByReimport
        }

        return try await removeAndReadd(
            identifier: identifier,
            accountID: accountID,
            displayName: displayName
        )
    }

    /// R16 (b) through (i). Every step is in the order the spec fixes it in, and the two writes to
    /// the marker are the two moments where a crash changes what the user can be told.
    private func removeAndReadd(
        identifier: DomainIdentifier,
        accountID: String,
        displayName: String
    ) async throws -> RebuildOutcome {
        // (b) — before any call that can relocate data, and flushed.
        var marker = RebuildMarker(
            domainIdentifier: identifier,
            accountID: accountID,
            displayName: displayName,
            startedAt: now()
        )
        try markers.saveRebuildMarker(marker)

        // (c) — temporary, because this disconnection is for the duration of a repair.
        // `DisconnectionOptionsTemporary` is documented for "during e.g. an update", where the
        // non-temporary form SCR-0004 uses is "in preparation of a log-out".
        try await manager.disconnectTemporarily(identifier, reason: "rebuilding this location")

        // (d)
        try await manager.waitForStabilization(identifier)

        // (e) — R18. `.preserveDownloadedUserData` is correct here only because R17 refused while
        // anything was dirty or pending, so the set `.preserveDirtyUserData` exists to rescue is
        // empty at this instant.
        let preservedLocation = try await manager.removeDomain(
            identifier,
            mode: .preserveDownloadedUserData
        )

        // (f) — the moment the URL exists, and before anything else.
        if let preservedLocation {
            marker.preservedLocation = preservedLocation
            try markers.saveRebuildMarker(marker)
        }

        // (g)
        let remaining = try await manager.getDomains()
        if remaining.contains(where: { $0.identifier == identifier }) {
            throw RebuildError.domainStillRegisteredAfterRemoval(identifier)
        }

        guard let preservedLocation else {
            // Nothing was preserved, so there is nothing to import from and `importDomain` has no
            // meaning. The domain is re-added empty and refills from Drive — which is the correct
            // behaviour for a location that had no downloaded content to keep.
            try await manager.add(identifier: identifier, displayName: displayName)
            try await manager.reconnect(identifier)
            markers.clearRebuildMarker()
            return .rebuilt(preservedLocation: nil)
        }

        // (h)
        do {
            try await manager.importDomain(
                identifier: identifier,
                displayName: displayName,
                fromDirectoryAt: preservedLocation
            )
        } catch {
            // R20 — the domain comes back either way, so Finder is not left without the location,
            // and the preserved directory is handed to the user by path. **Scrim never deletes
            // it**, and the marker is cleared only after the re-add so an interruption here is
            // still recoverable.
            log.error("importing the preserved directory failed; re-adding the domain", error: error)
            try await manager.add(identifier: identifier, displayName: displayName)
            try await manager.reconnect(identifier)
            markers.clearRebuildMarker()
            return .importFailed(
                preservedLocation: preservedLocation,
                reason: String(describing: error)
            )
        }

        // (i) — `importDomain` completing is `importDidFinish` having run on the extension side.
        markers.clearRebuildMarker()
        try await manager.reconnect(identifier)
        return .rebuilt(preservedLocation: preservedLocation)
    }

    /// R21 — resumes a rebuild whose `preservedLocation` is known, from step (g).
    ///
    /// It never re-runs `removeDomain`: the domain is already gone, and a second removal against a
    /// domain the system does not have is at best a no-op and at worst a second preserved
    /// directory nobody records.
    public func resume(
        marker: RebuildMarker,
        preservedLocation: URL
    ) async throws -> RebuildOutcome {
        let identifier = marker.domainIdentifier
        let remaining = try await manager.getDomains()
        if remaining.contains(where: { $0.identifier == identifier }) {
            throw RebuildError.domainStillRegisteredAfterRemoval(identifier)
        }

        do {
            try await manager.importDomain(
                identifier: identifier,
                displayName: marker.displayName,
                fromDirectoryAt: preservedLocation
            )
        } catch {
            log.error("resumed import failed; re-adding the domain", error: error)
            try await manager.add(identifier: identifier, displayName: marker.displayName)
            try await manager.reconnect(identifier)
            markers.clearRebuildMarker()
            return .importFailed(
                preservedLocation: preservedLocation,
                reason: String(describing: error)
            )
        }

        markers.clearRebuildMarker()
        try await manager.reconnect(identifier)
        return .rebuilt(preservedLocation: preservedLocation)
    }
}
