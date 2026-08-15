import Foundation
import SyncStore

/// Clause 16's first half — reading the account's export matrix and putting it where the static
/// menu predicate can reach it.
///
/// **Once per account per session.** Drive's export matrix changes on Google's release cadence,
/// not the user's, so a refresh per enumeration would spend quota on an answer that does not move.
/// The consequence is stated rather than hidden: `canExport` is published onto items at
/// enumeration, so a change in the account's export set is reflected on the *next* enumeration.
///
/// The write is extension-role, which is where this diverges from clause 16's wording. The clause
/// says "the host app calls `about.get`… stores the resulting MIME-type set in the shared store",
/// but SCR-0001 R4 makes the extension the sole writer of sync state and `writeSyncState` enforces
/// it at runtime. Nothing observable in the clause depends on which process issued the HTTP
/// request, so the role discipline wins and this runs where the writes are legal.
/// - Composition: unreachable - nothing in `Sources/` constructs this. SCR-0011 built the
///   periodic refresh of Drive's export-format table and no root schedules it, so the table is
///   only ever the one compiled in. Recorded in `ReachabilityTests.knownUnreachable`.
public actor ExportFormatRefresh {
    private let domainId: String
    private let store: ExtensionStoring
    private let client: DriveListing
    private var refreshed = false

    public init(domainId: String, store: ExtensionStoring, client: DriveListing) {
        self.domainId = domainId
        self.store = store
        self.client = client
    }

    /// Reads `about.get` and replaces the stored matrix, at most once for the life of this
    /// instance. A failure is **not** latched: an account whose first refresh hit a rate limit
    /// would otherwise never learn its export set for the rest of the session, and Export Copy
    /// would be absent from every menu until the extension restarted.
    public func refreshIfNeeded() async throws {
        guard !refreshed else { return }
        let formats = try await client.exportFormats()
        try store.replaceExportFormats(domainId: domainId, formats: formats)
        refreshed = true
    }

    /// The catalogue as stored. Reads nothing from the network, so an enumeration page can ask it
    /// per item without cost — and returns the empty catalogue where the refresh has not landed,
    /// which reads as "not exportable" and keeps Export Copy out of the menu rather than offering
    /// an action that would fail.
    public func catalog() throws -> ExportFormatCatalog {
        ExportFormatCatalog(formats: try store.exportFormats(domainId: domainId))
    }
}
