import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Scaffolding for the SCR-0013 suite.
///
/// The sink is a recorder rather than a stub, because most of this feature's criteria are
/// assertions about *how* results reached the observer — how many per call, in what order, and
/// whether anything arrived after the terminal flag — not about what came back.
final class RecordingSearchSink: SearchResultSink, @unchecked Sendable {
    private let lock = NSLock()

    /// One entry per `deliver` call, so "no single call exceeded the bound" is assertable. A flat
    /// list of hits would answer "did 50 results arrive", which is true of the call that crashes
    /// the extension process.
    private(set) var deliveries: [[SearchHit]] = []
    private(set) var finishedPages: [Data?] = []
    private(set) var errors: [Error] = []

    private var maximum: Int

    init(maximumResultsPerPage: Int = 100) {
        self.maximum = maximumResultsPerPage
    }

    var maximumResultsPerPage: Int {
        lock.lock()
        defer { lock.unlock() }
        return maximum
    }

    func deliver(_ hits: [SearchHit]) {
        lock.lock()
        deliveries.append(hits)
        lock.unlock()
    }

    func finishEnumerating(upTo page: Data?) {
        lock.lock()
        finishedPages.append(page)
        lock.unlock()
    }

    func finishEnumerating(error: Error) {
        lock.lock()
        errors.append(error)
        lock.unlock()
    }

    var allHits: [SearchHit] {
        lock.lock()
        defer { lock.unlock() }
        return deliveries.flatMap { $0 }
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return deliveries.count + finishedPages.count + errors.count
    }
}

/// AC18's instrument. It records `(key, amount)` pairs and nothing else, because there is nothing
/// else to record — the protocol has no member that accepts text.
final class RecordingSearchCounters: SearchCounting, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var records: [(key: CounterKey, amount: Int64)] = []

    func increment(_ key: CounterKey, by amount: Int64) {
        lock.lock()
        records.append((key, amount))
        lock.unlock()
    }

    func total(_ key: CounterKey) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return records.filter { $0.key == key }.reduce(0) { $0 + $1.amount }
    }

    /// Everything this recorder holds, rendered as text. AC18 asserts a sentinel query appears
    /// nowhere in it — over the rendered form rather than over the keys, so a future field that
    /// did carry text would be caught.
    func renderedRecords() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return records.map { "\($0.key.rawValue)=\($0.amount)" }
    }
}

enum SearchFixtures {
    static let domainId = "domain-scr0013"
    static let domainIdentifier = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
    static let otherDomainId = "domain-scr0013-b"
    static let otherDomainIdentifier = "11111111-2222-3333-4444-555555555555"

    static func makeStore() throws -> (store: ExtensionStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0013Tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        return (store, directory)
    }

    static func file(
        id: String,
        name: String? = nil,
        mimeType: String = DriveMimeType.binary,
        size: Int64? = 1_024,
        createdTime: String? = "2026-08-01T09:00:00.000Z",
        modifiedTime: String? = "2026-08-15T10:00:00.000Z",
        viewedByMeTime: String? = "2026-08-14T18:30:00.000Z",
        driveId: String? = nil
    ) -> DriveFile {
        DriveFile(
            id: id,
            name: name ?? "\(id).bin",
            mimeType: mimeType,
            parents: ["root"],
            driveId: driveId,
            version: 3,
            modifiedTime: modifiedTime,
            createdTime: createdTime,
            viewedByMeTime: viewedByMeTime,
            size: size,
            md5Checksum: "d41d8cd98f00b204e9800998ecf8427e",
            headRevisionId: "rev-\(id)"
        )
    }

    /// A session wired to doubles, with the debounce and the backoff instantaneous.
    static func makeSession(
        query: String = "report q3",
        desiredNumberOfResults: Int = 0,
        domainId: String = SearchFixtures.domainId,
        domainIdentifier: String = SearchFixtures.domainIdentifier,
        store: ExtensionStoring,
        client: DriveListing,
        budget: SearchBudgetKeeper = SearchBudgetKeeper(),
        counters: SearchCounting = NullSearchCounters(),
        sleeper: Sleeping = RecordingSleeper()
    ) -> SearchSession {
        SearchSession(
            request: SearchRequest(
                query: query,
                desiredNumberOfResults: desiredNumberOfResults
            ),
            domainId: domainId,
            domainIdentifier: domainIdentifier,
            store: store,
            client: client,
            budget: budget,
            counters: counters,
            sleeper: sleeper,
            jitter: RecordingJitter(fraction: 0)
        )
    }
}

/// AC20's negative instrument: a credential store that records every write, so "the search path
/// wrote nothing" is a measurement rather than an absence nobody looked for.
///
/// It carries its own positive control (`sample`) because a double that could not record a write
/// would report a clean result whatever the code did.
final class RecordingCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: StoredCredential] = [:]
    private(set) var savedAccounts: [String] = []
    private(set) var deletedAccounts: [String] = []

    static let sample = StoredCredential(
        accountID: "control",
        refreshToken: RefreshToken("refresh"),
        accessToken: nil,
        accessTokenExpiry: nil
    )

    func load(account: String) throws -> StoredCredential? {
        lock.lock()
        defer { lock.unlock() }
        return items[account]
    }

    func save(_ credential: StoredCredential) throws {
        lock.lock()
        items[credential.accountID] = credential
        savedAccounts.append(credential.accountID)
        lock.unlock()
    }

    func save(account: String, credential: StoredCredential) throws {
        try save(credential)
    }

    func delete(account: String) throws {
        lock.lock()
        items[account] = nil
        deletedAccounts.append(account)
        lock.unlock()
    }
}
