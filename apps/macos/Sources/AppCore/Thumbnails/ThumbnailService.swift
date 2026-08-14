import Foundation
import SyncStore

/// The entry point the extension calls, and the only object in this module that knows the others
/// exist. It owns **no policy of its own** — every decision below is delegated to a named type.
///
/// - Composition: extension
///
/// R24: the extension-side conformance forwards four parameters here and forwards results back. It
/// contains no branch on HTTP status, size, host, cache state or concurrency, so AC1–AC13 and
/// AC15–AC17 all pass with only the `AppCore` target built.
///
/// **Nothing here can cause a materialization.** There is no content collaborator in this type's
/// dependencies — R14's channel is `InteractiveFetchCounting`, which vends an `Int`. AC1's "zero
/// calls" is therefore a structural property, not a discipline.
public final class ThumbnailService: @unchecked Sendable {
    private let domainId: String
    private let domainIdentifier: String
    private let store: StoreReading
    private let metadataRecorder: ThumbnailMetadataRecording
    private let drive: DriveListing
    private let cache: ThumbnailCaching
    private let scheduler: ThumbnailScheduler
    private let tokens: ThumbnailTokenProviding
    private let configuration: ThumbnailConfiguration

    /// R3 — the `files.get` memo, **including negative results**, so the call is not repeated per
    /// keystroke of scrolling. It outlives a batch on purpose: Finder issues a fresh batch per
    /// scroll tick, and a per-batch memo would be a fresh `files.get` per item per tick.
    private let memoLock = NSLock()
    private var metadataMemo: [String: DriveThumbnailMetadata] = [:]

    public init(
        domainId: String,
        domainIdentifier: String,
        store: StoreReading,
        drive: DriveListing,
        cache: ThumbnailCaching,
        scheduler: ThumbnailScheduler,
        tokens: ThumbnailTokenProviding,
        metadataRecorder: ThumbnailMetadataRecording = DiscardingThumbnailMetadataRecorder(),
        configuration: ThumbnailConfiguration = ThumbnailConfiguration()
    ) {
        self.domainId = domainId
        self.domainIdentifier = domainIdentifier
        self.store = store
        self.drive = drive
        self.cache = cache
        self.scheduler = scheduler
        self.tokens = tokens
        self.metadataRecorder = metadataRecorder
        self.configuration = configuration
    }

    /// Returns synchronously with the `Progress` the system cancels through (R21), before any
    /// result has landed.
    @discardableResult
    public func fetchThumbnails(
        for identifiers: [String],
        perThumbnail: @escaping @Sendable (String, Data?, Error?) -> Void,
        completion: @escaping @Sendable (Error?) -> Void
    ) -> Progress {
        let batch = ThumbnailBatch(
            identifiers: identifiers,
            perThumbnail: perThumbnail,
            completion: completion
        )
        batch.progress.cancellationHandler = { [weak batch] in batch?.cancel() }

        guard !identifiers.isEmpty else {
            batch.finish(error: nil)
            return batch.progress
        }

        let worker = Task.detached(priority: .utility) { [self] in
            await withTaskGroup(of: Void.self) { group in
                for identifier in identifiers {
                    // No `mayStart` gate here on purpose. Every task runs, does its own local
                    // store and cache reads, and gates immediately before the first thing that
                    // needs the network or a credential — so a global failure still skips the
                    // identifiers it applies to (R19), while an item that can be answered entirely
                    // from disk is still answered.
                    group.addTask { [self] in
                        await resolve(identifier, in: batch)
                    }
                }
                await group.waitForAll()
            }
            // R19 — after every per-item handler that will be called, exactly once. A cancelled
            // batch has already finished from its cancellation handler; `finish` is idempotent.
            batch.finish(error: batch.pendingAbortError)
        }
        batch.adopt(worker: worker)
        return batch.progress
    }

    // MARK: - One identifier

    private func resolve(_ identifier: String, in batch: ThumbnailBatch) async {
        do {
            let outcome = try await outcome(for: identifier, in: batch)
            batch.complete(identifier, data: outcome.data, error: outcome.error)
        } catch is ThumbnailSkipped {
            // R19/R21 — this identifier reaches no terminal outcome, so **no per-item handler is
            // called for it** and the progress counter does not move. Those are the only two cases
            // in which that is true.
            return
        } catch let abort as ThumbnailAbort {
            // R19 — a global failure. The identifiers that have not landed are skipped, and the
            // completion error applies to them.
            batch.abort(abort.underlying)
        } catch {
            batch.complete(identifier, data: nil, error: error)
        }
    }

    private struct Outcome {
        var data: Data?
        var error: Error?
        static let noThumbnail = Outcome(data: nil, error: nil)
        static func image(_ data: Data) -> Outcome { Outcome(data: data, error: nil) }
        static func failed(_ failure: ThumbnailFailure) -> Outcome {
            Outcome(data: nil, error: failure.asNSError)
        }
    }

    /// A global failure, distinguished from a per-item one by being thrown rather than returned.
    private struct ThumbnailAbort: Error {
        var underlying: Error
    }

    /// This identifier reaches no terminal outcome — the batch was cancelled (R21) or globally
    /// failed (R19) before its network work began. Distinct from `(nil, nil)`, which *is* a terminal
    /// outcome and does call a per-item handler.
    private struct ThumbnailSkipped: Error {}

    private func outcome(for identifier: String, in batch: ThumbnailBatch) async throws -> Outcome {
        guard
            let parsed = DriveItemIdentifier(rawValue: identifier),
            parsed.domainIdentifier == domainIdentifier
        else {
            return .failed(.unknownItem(identifier: identifier))
        }
        let fileId = parsed.fileId
        let row = try? store.item(domainId: domainId, fileId: fileId)

        // R6's hard cap lives in these two counters, and they are per item per batch — **not per
        // failure class**. A per-class counter satisfies AC4 and AC4b individually while permitting
        // GET(401) → refresh → GET(403) → files.get → GET, which is three image GETs against a cap
        // that says two. Only the mixed sequence tests the rule R6 actually states.
        var imageRequests = 0
        var metadataRequests = 0

        var decision = ThumbnailPolicy.decide(row: row)
        if case .needsMetadata = decision {
            if let memo = memoisedMetadata(fileId) {
                decision = ThumbnailPolicy.decide(metadata: memo)
            } else {
                guard metadataRequests < configuration.maximumMetadataRequestsPerItem else {
                    return .failed(.retryBudgetExhausted)
                }
                // The `files.get` is network work and costs 5 quota units, so it gates the same way
                // an image GET does: a globally-failed or cancelled batch spends nothing further.
                if !batch.mayStart || Task.isCancelled { throw ThumbnailSkipped() }
                metadataRequests += 1
                let metadata = try await fetchMetadata(fileId: fileId, row: row, batch: batch)
                decision = ThumbnailPolicy.decide(metadata: metadata)
            }
        }

        guard case var .fetch(link, version) = decision else { return .noThumbnail }

        // R8 — **the cache read comes before everything with a gate on it.** A hit issues no
        // request, needs no credential and consumes no admission slot, so neither a user download
        // (R14) nor a batch-wide credential failure (R19) has any bearing on it. Reading it inside
        // the loop, after the `mayStart` gate, made a signed-out account blank its own cached
        // previews as soon as one sibling item failed to get a token — which is the state SCR-0004
        // clause 16a spent a criterion promising stays browsable.
        if let cached = cachedImage(fileId: fileId, version: version) { return .image(cached) }

        var tokenRefreshed = false
        var metadataRefreshed = false

        while true {
            if !batch.mayStart || Task.isCancelled { throw ThumbnailSkipped() }

            guard imageRequests < configuration.maximumImageRequestsPerItem else {
                return .failed(.retryBudgetExhausted)
            }
            let key = ThumbnailKey(fileId: fileId, thumbnailVersion: version)
            guard let url = URL(string: link) else { return .failed(.hostRejected(host: link)) }
            // R5 — refused before a request is composed, so the bearer token is never attached to a
            // URL bound for a host outside the allowlist.
            guard ThumbnailHostPolicy.allows(url) else {
                return .failed(.hostRejected(host: url.host ?? link))
            }

            let token: String
            do {
                token = try await tokens.accessToken(forcingRefresh: tokenRefreshed)
            } catch {
                // Credentials are an account-wide fact, not an item-wide one: every remaining
                // identifier would fail the same way, so this is R19's global error.
                throw ThumbnailAbort(underlying: ThumbnailFailure.notAuthenticated.asNSError)
            }

            let staged = try stagingURL(key: key)
            imageRequests += 1
            let result = await scheduler.withAdmission {
                await scheduler.transport.stream(
                    ThumbnailRequestBuilder.request(link: url, accessToken: token),
                    to: staged,
                    chunkBytes: configuration.streamChunkBytes,
                    byteCap: configuration.maxThumbnailBytes
                )
            }

            switch result {
            case let .failure(error):
                cache.discard(staged: staged)
                if let transport = error as? ThumbnailTransportError {
                    switch transport {
                    case let .redirectRefused(host):
                        return .failed(.redirectRefused(host: host))
                    case let .batchFailure(domain, code):
                        throw ThumbnailAbort(
                            underlying: NSError(domain: domain, code: code)
                        )
                    case let .transport(domain, code):
                        return .failed(.transport(domain: domain, code: code))
                    }
                }
                let nsError = error as NSError
                return .failed(.transport(domain: nsError.domain, code: nsError.code))

            case let .success(report):
                // R11 — abandoned mid-stream, partial file removed, reported as **no thumbnail**.
                // Not a transient error: the next attempt reads the same bytes and hits the same
                // cap, which is the closed retry loop SCR-0006 documents.
                if report.exceededByteCap {
                    cache.discard(staged: staged)
                    return .noThumbnail
                }

                if report.isSuccess {
                    guard let data = readStaged(staged), ImageSignature.container(of: data) != nil
                    else {
                        // R9 — no cache entry, and the store's thumbnail columns are left as they
                        // were. `Content-Type` was never consulted.
                        cache.discard(staged: staged)
                        return .failed(.invalidImageData)
                    }
                    scheduler.noteSucceeded()
                    if let key {
                        try? cache.commit(staged: staged, key: key, domainId: domainId)
                    } else {
                        // No `thumbnailVersion` — uncacheable rather than cached under a
                        // placeholder that could never be invalidated.
                        cache.discard(staged: staged)
                    }
                    try? metadataRecorder.recordThumbnailMetadata(
                        domainId: domainId,
                        fileId: fileId,
                        thumbnailLink: link,
                        thumbnailVersion: version,
                        hasThumbnail: true
                    )
                    return .image(data)
                }

                cache.discard(staged: staged)
                switch report.status {
                case 401 where !tokenRefreshed:
                    // R6 — the credential is stale, not the link. One forced refresh, one retry of
                    // the same URL, and **zero** `files.get`.
                    tokenRefreshed = true
                    continue

                case 403, 404:
                    // R6 — the link expired or the file moved. The cap is tested *before* the
                    // refresh is spent: a `files.get` bought for a retry that cannot happen is a
                    // quota unit spent on nothing, and it is what makes AC4c's sequence issue zero
                    // of them rather than one.
                    guard
                        !metadataRefreshed,
                        imageRequests < configuration.maximumImageRequestsPerItem,
                        metadataRequests < configuration.maximumMetadataRequestsPerItem
                    else { return .failed(.http(status: report.status)) }
                    metadataRefreshed = true
                    metadataRequests += 1
                    let metadata = try await fetchMetadata(fileId: fileId, row: row, batch: batch)
                    guard case let .fetch(newLink, newVersion) = ThumbnailPolicy.decide(
                        metadata: metadata
                    ) else { return .noThumbnail }
                    link = newLink
                    version = newVersion
                    // The refreshed version may name an entry we already hold — a link expires long
                    // before the image it points at changes.
                    if let cached = cachedImage(fileId: fileId, version: version) {
                        return .image(cached)
                    }
                    continue

                case 429:
                    // R17 — backoff on this scheduler alone, no user-visible error state, content
                    // transfers untouched.
                    scheduler.noteRateLimited(retryAfter: report.retryAfter)
                    guard imageRequests < configuration.maximumImageRequestsPerItem else {
                        return .failed(.http(status: 429))
                    }
                    continue

                default:
                    return .failed(.http(status: report.status))
                }
            }
        }
    }

    // MARK: - Collaborator calls

    private func fetchMetadata(
        fileId: String,
        row: Item?,
        batch: ThumbnailBatch
    ) async throws -> DriveThumbnailMetadata {
        let request = DriveThumbnailMetadataRequest(fileId: fileId, resourceKey: row?.resourceKey)
        do {
            let metadata = try await scheduler.withAdmission {
                try await drive.thumbnailMetadata(request)
            }
            memoLock.withLock { metadataMemo[fileId] = metadata }
            return metadata
        } catch {
            // A negative memo is not written for a *failed* call: "we could not ask" and "there is
            // nothing there" are different answers, and memoising the first as the second would
            // blank the item until the process restarts.
            throw error
        }
    }

    private func memoisedMetadata(_ fileId: String) -> DriveThumbnailMetadata? {
        memoLock.withLock { metadataMemo[fileId] }
    }

    /// R8 / R12 — a cache read, with the lease taken before the bytes are opened and released on
    /// success *and* on failure.
    private func cachedImage(fileId: String, version: String?) -> Data? {
        guard
            let key = ThumbnailKey(fileId: fileId, thumbnailVersion: version),
            let lease = cache.openForReading(key, domainId: domainId)
        else { return nil }
        defer { lease.release() }
        return try? cache.bytes(of: lease)
    }

    private func stagingURL(key: ThumbnailKey?) throws -> URL {
        if let key { return try cache.stagingLocation(for: key, domainId: domainId) }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("scrim-thumb-\(UUID().uuidString).partial")
    }

    /// Bounded read-back. The transfer streamed to disk (R10); this reads at most the same cap the
    /// transport enforced, because the system's per-item handler takes `NSData`.
    private func readStaged(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard
            let data = try? handle.read(upToCount: Int(configuration.maxThumbnailBytes)),
            !data.isEmpty
        else { return nil }
        return data
    }
}
