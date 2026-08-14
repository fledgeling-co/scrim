import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC3, AC12 and AC19 — the key, the bound, the lease, and the two cache-lifecycle paths that
/// behave **oppositely**.
final class ThumbnailCacheTests: XCTestCase {

    private func makeCache(
        configuration: ThumbnailConfiguration = ThumbnailConfiguration(),
        clock: DateProviding = SystemClock()
    ) throws -> (DiskThumbnailCache, URL) {
        let directory = try ThumbnailFixtures.makeCacheDirectory()
        return (
            DiskThumbnailCache(
                location: FixedAppGroupLocation(directory: directory),
                configuration: configuration,
                clock: clock
            ),
            directory
        )
    }

    private func seed(
        _ cache: DiskThumbnailCache,
        key: ThumbnailKey,
        domainId: String,
        bytes: Int
    ) throws {
        let staged = try cache.stagingLocation(for: key, domainId: domainId)
        try Data(repeating: 0x41, count: bytes).write(to: staged)
        try cache.commit(staged: staged, key: key, domainId: domainId)
    }

    // MARK: - R7 — the two-component key

    /// **The key has two components, and no initialiser takes a size.** No documented Drive
    /// parameter requests a thumbnail at a chosen size, so every size fetches the same URL and
    /// stores identical bytes; a size component would multiply the 200 MB budget by a number nobody
    /// can predict, control or observe.
    func testTheKeyIsFileIdAndVersionOnly() {
        let a = ThumbnailKey(fileId: "file", thumbnailVersion: "1")
        let b = ThumbnailKey(fileId: "file", thumbnailVersion: "2")
        let c = ThumbnailKey(fileId: "other", thumbnailVersion: "1")
        XCTAssertEqual(a, ThumbnailKey(fileId: "file", thumbnailVersion: "1"))
        XCTAssertNotEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertNotEqual(a?.filename, b?.filename)
        XCTAssertNotEqual(a?.filename, c?.filename)
    }

    /// A missing version is **uncacheable**, not cached under a placeholder: the version is the only
    /// invalidation signal, and an entry stored without one could never be superseded.
    func testAKeyWithNoVersionCannotBeConstructed() {
        XCTAssertNil(ThumbnailKey(fileId: "file", thumbnailVersion: nil))
        XCTAssertNil(ThumbnailKey(fileId: "file", thumbnailVersion: ""))
        XCTAssertNil(ThumbnailKey(fileId: "", thumbnailVersion: "1"))
    }

    /// Filename-unsafe ids do not collide onto one path — a collision would serve one file's
    /// preview for another.
    func testTwoIdsThatSanitiseAlikeGetDistinctFilenames() {
        let a = ThumbnailKey(fileId: "a/b", thumbnailVersion: "1")!
        let b = ThumbnailKey(fileId: "a:b", thumbnailVersion: "1")!
        XCTAssertNotEqual(a.filename, b.filename)
        XCTAssertFalse(a.filename.contains("/"))
    }

    /// AC3 — two batches for the same `{fileId, thumbnailVersion}` produce **one** HTTP request;
    /// changing only `thumbnailVersion` produces a second.
    func testASecondBatchIsACacheHitAndANewVersionIsNot() throws {
        let h = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "item",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                )
            ]
        )
        defer { h.tearDown() }

        runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("item")])
        runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("item")])
        XCTAssertEqual(h.transport.requestCount, 1, "the second batch was not served from cache")

        // Only the version moves.
        try h.store.upsertItems([
            ThumbnailFixtures.row(
                fileId: "item",
                thumbnailLink: ThumbnailFixtures.allowedLink,
                thumbnailVersion: "2",
                hasThumbnail: true
            )
        ])
        runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("item")])
        XCTAssertEqual(h.transport.requestCount, 2, "a new thumbnailVersion did not refetch")
    }

    /// AC8's other half, and R8 — **a cache hit is served without any network call.** Asserted by
    /// making the transport fail: a hit that reached it would show up as an error.
    func testACacheHitIssuesNoRequestAtAll() throws {
        let h = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "item",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                )
            ]
        )
        defer { h.tearDown() }

        runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("item")])
        h.transport.responses = [ThumbnailFixtures.allowedLink: [.status(500)]]

        let (_, result) = runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("item")])
        XCTAssertEqual(result.itemsWithImages.count, 1)
        XCTAssertEqual(h.transport.requestCount, 1)
    }

    // MARK: - R12

    /// AC12 — a cache seeded past its configured bound evicts least-recently-used entries down to
    /// it. Asserted against the injected `maxCacheBytes`, never the default literal.
    func testEvictionBringsTheCacheBackUnderItsConfiguredBound() throws {
        let configuration = ThumbnailConfiguration(maxCacheBytes: 3_000)
        let clock = ThumbnailClock()
        let (cache, directory) = try makeCache(configuration: configuration, clock: clock)
        defer { try? FileManager.default.removeItem(at: directory) }

        for index in 1...4 {
            let key = ThumbnailKey(fileId: "f\(index)", thumbnailVersion: "1")!
            try seed(cache, key: key, domainId: ThumbnailFixtures.domainId, bytes: 1_000)
            clock.advance(60)
        }

        XCTAssertLessThanOrEqual(try cache.totalBytes(), configuration.maxCacheBytes)
        // LRU: the oldest went first, the newest survived.
        XCTAssertNil(
            cache.openForReading(
                ThumbnailKey(fileId: "f1", thumbnailVersion: "1")!,
                domainId: ThumbnailFixtures.domainId
            )
        )
        XCTAssertNotNil(
            cache.openForReading(
                ThumbnailKey(fileId: "f4", thumbnailVersion: "1")!,
                domainId: ThumbnailFixtures.domainId
            )
        )
    }

    /// AC12's other half — **an entry holding an open read lease is skipped rather than evicted**,
    /// and the cache is permitted to exceed the bound while every candidate is leased. Eviction
    /// resumes when the lease closes.
    func testALeasedEntryIsSkippedAndTheCacheMayExceedItsBound() throws {
        let configuration = ThumbnailConfiguration(maxCacheBytes: 1_500)
        let clock = ThumbnailClock()
        let (cache, directory) = try makeCache(configuration: configuration, clock: clock)
        defer { try? FileManager.default.removeItem(at: directory) }

        let oldest = ThumbnailKey(fileId: "old", thumbnailVersion: "1")!
        try seed(cache, key: oldest, domainId: ThumbnailFixtures.domainId, bytes: 1_000)
        clock.advance(60)

        // Hold a lease on the oldest — the entry eviction would otherwise take first.
        let lease = cache.openForReading(oldest, domainId: ThumbnailFixtures.domainId)
        XCTAssertNotNil(lease)
        XCTAssertEqual(cache.leaseCount(for: oldest, domainId: ThumbnailFixtures.domainId), 1)

        clock.advance(60)
        let newer = ThumbnailKey(fileId: "new", thumbnailVersion: "1")!
        try seed(cache, key: newer, domainId: ThumbnailFixtures.domainId, bytes: 1_000)

        XCTAssertNotNil(
            cache.openForReading(oldest, domainId: ThumbnailFixtures.domainId),
            "a leased entry was evicted"
        )
        XCTAssertGreaterThan(
            try cache.totalBytes(),
            configuration.maxCacheBytes,
            "eviction blocked on the lease instead of leaving the cache over bound"
        )

        // Release, and eviction makes progress on the next commit.
        lease?.release()
        XCTAssertEqual(cache.leaseCount(for: oldest, domainId: ThumbnailFixtures.domainId), 0)
        clock.advance(60)
        try seed(
            cache,
            key: ThumbnailKey(fileId: "newest", thumbnailVersion: "1")!,
            domainId: ThumbnailFixtures.domainId,
            bytes: 500
        )
        XCTAssertLessThanOrEqual(try cache.totalBytes(), configuration.maxCacheBytes)
    }

    /// A lease released only by `deinit` still releases. A leaked lease is not a slow leak: it is an
    /// entry that can never be evicted again.
    func testALeaseReleasesFromDeinit() throws {
        let (cache, directory) = try makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = ThumbnailKey(fileId: "leaky", thumbnailVersion: "1")!
        try seed(cache, key: key, domainId: ThumbnailFixtures.domainId, bytes: 10)

        do {
            let lease = cache.openForReading(key, domainId: ThumbnailFixtures.domainId)
            XCTAssertNotNil(lease)
            XCTAssertEqual(cache.leaseCount(for: key, domainId: ThumbnailFixtures.domainId), 1)
        }
        XCTAssertEqual(cache.leaseCount(for: key, domainId: ThumbnailFixtures.domainId), 0)
    }

    // MARK: - R25 / AC19 — split, because the two paths behave oppositely

    /// AC19a — **removal.** After a `purgeDomain` signal, no entry for any of that account's file
    /// ids remains, and none reappears after the cache is reopened over the same directory.
    func testPurgeDomainRemovesEveryEntryDurably() throws {
        let (cache, directory) = try makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        let other = "domain-other"

        for index in 1...3 {
            try seed(
                cache,
                key: ThumbnailKey(fileId: "f\(index)", thumbnailVersion: "1")!,
                domainId: ThumbnailFixtures.domainId,
                bytes: 100
            )
        }
        try seed(
            cache,
            key: ThumbnailKey(fileId: "keep", thumbnailVersion: "1")!,
            domainId: other,
            bytes: 100
        )

        try cache.purgeDomain(ThumbnailFixtures.domainId)
        XCTAssertEqual(try cache.entryCount(domainId: ThumbnailFixtures.domainId), 0)
        XCTAssertEqual(try cache.entryCount(domainId: other), 1, "another account was purged too")

        // Durable across a reopen.
        let reopened = DiskThumbnailCache(location: FixedAppGroupLocation(directory: directory))
        XCTAssertEqual(try reopened.entryCount(domainId: ThumbnailFixtures.domainId), 0)
        XCTAssertEqual(try reopened.entryCount(domainId: other), 1)
    }

    /// The purge reaches the cache through SCR-0004's own signal, not a parallel one.
    func testTheCacheConformsToTheDomainPurgeSignal() throws {
        let (cache, directory) = try makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        try seed(
            cache,
            key: ThumbnailKey(fileId: "f", thumbnailVersion: "1")!,
            domainId: ThumbnailFixtures.domainId,
            bytes: 10
        )
        let purge: DomainPurging = cache
        try purge.purgeDomain(ThumbnailFixtures.domainId)
        XCTAssertEqual(try cache.entryCount(domainId: ThumbnailFixtures.domainId), 0)
    }

    /// AC19b — **sign-out.** Every existing entry is still present and still served, and the feature
    /// issues **zero** thumbnail HTTP requests until credentials return.
    ///
    /// *Would pass while broken:* the spec's earlier combined "removal / sign-out" assertion, which
    /// is satisfied by purging on both — and that blanks a domain SCR-0004 clause 16a promised stays
    /// browsable, which reads to a user as "signing out deleted my files".
    func testSignOutKeepsEveryEntryAndIssuesNoRequests() throws {
        let h = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "cached",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                ),
                ThumbnailFixtures.row(
                    fileId: "uncached",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "2",
                    hasThumbnail: true
                ),
            ]
        )
        defer { h.tearDown() }

        runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("cached")])
        XCTAssertEqual(try h.cache.entryCount(domainId: ThumbnailFixtures.domainId), 1)

        // Sign out: the credential is gone. No purge signal is sent — that belongs to removal.
        h.tokens.failure = AuthError.needsReauthorization
        let requestsBefore = h.transport.requestCount

        let (_, result) = runBatch(
            h.service,
            identifiers: [
                ThumbnailFixtures.identifier("cached"), ThumbnailFixtures.identifier("uncached"),
            ]
        )

        XCTAssertEqual(
            try h.cache.entryCount(domainId: ThumbnailFixtures.domainId),
            1,
            "sign-out deleted a cache entry"
        )
        XCTAssertEqual(
            result.itemsWithImages.first?.data,
            ThumbnailFixtures.pngBytes,
            "the cached preview stopped being served after sign-out"
        )
        XCTAssertEqual(
            h.transport.requestCount,
            requestsBefore,
            "a thumbnail request was issued with no credential"
        )
    }
}

/// AC19a's wiring half — the signal reaches the cache, not merely that the cache could receive one.
final class CompositeDomainPurgeTests: XCTestCase {

    /// One `purgeDomain` reaches both the shared store and the thumbnail cache.
    ///
    /// *Would pass while broken:* asserting that `DiskThumbnailCache` conforms to `DomainPurging`.
    /// `DomainCoordinator` takes a single purge, so a conformance nobody composed leaves a directory
    /// of legible renderings of the removed account's private documents on disk.
    func testOneSignalReachesEveryMember() throws {
        let directory = try ThumbnailFixtures.makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DiskThumbnailCache(location: FixedAppGroupLocation(directory: directory))
        let key = ThumbnailKey(fileId: "f", thumbnailVersion: "1")!
        let staged = try cache.stagingLocation(for: key, domainId: ThumbnailFixtures.domainId)
        try Data([1, 2, 3]).write(to: staged)
        try cache.commit(staged: staged, key: key, domainId: ThumbnailFixtures.domainId)

        let store = RecordingDomainPurge()
        let composite = CompositeDomainPurge([store, cache])
        try composite.purgeDomain(ThumbnailFixtures.domainId)

        XCTAssertEqual(store.purgedDomains, [ThumbnailFixtures.domainId])
        XCTAssertEqual(try cache.entryCount(domainId: ThumbnailFixtures.domainId), 0)
    }

    /// A member that throws does not strand the others, and the first error still surfaces — the
    /// caller's error handling was written against the store's purge.
    func testAFailingMemberDoesNotStopTheRest() throws {
        let directory = try ThumbnailFixtures.makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DiskThumbnailCache(location: FixedAppGroupLocation(directory: directory))
        let key = ThumbnailKey(fileId: "f", thumbnailVersion: "1")!
        let staged = try cache.stagingLocation(for: key, domainId: ThumbnailFixtures.domainId)
        try Data([1, 2, 3]).write(to: staged)
        try cache.commit(staged: staged, key: key, domainId: ThumbnailFixtures.domainId)

        struct Boom: Error {}
        let failing = RecordingDomainPurge(failure: Boom())
        let composite = CompositeDomainPurge([failing, cache])

        XCTAssertThrowsError(try composite.purgeDomain(ThumbnailFixtures.domainId)) { error in
            XCTAssertTrue(error is Boom)
        }
        XCTAssertEqual(
            try cache.entryCount(domainId: ThumbnailFixtures.domainId),
            0,
            "the store's failure stopped the thumbnail cache being purged"
        )
    }
}
