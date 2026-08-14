import FileProvider
import Foundation
import SyncStore

/// One user query, as the extension sees it.
public struct SearchRequest: Sendable, Equatable {
    public let query: String
    /// A hint. The header: "How many results the system is requesting… The extension may return
    /// more results than this." Zero or less means no hint was given (R24).
    public let desiredNumberOfResults: Int

    public init(query: String, desiredNumberOfResults: Int) {
        self.query = query
        self.desiredNumberOfResults = desiredNumberOfResults
    }
}

/// The search run loop: debounce, one request in flight, the terminal flag, the budget, the single
/// retry, paging, insert-if-absent and delivery.
///
/// **Every failure mode this feature has is silent except one.** An unset domain flag, an `and`
/// where an `or` belongs, the default Drive corpus, a long page token ending the enumeration, an
/// empty budget, a rate-limited page — all of them are indistinguishable from "Drive had no
/// matches". The loud one is delivering more than `maximumResultsPerPage` in a single page
/// enumeration, which crashes the extension process. That asymmetry is why the slice happens at
/// delivery, in one place, and why nothing here hands the sink an array it did not measure.
public final class SearchSession: @unchecked Sendable {
    private let request: SearchRequest
    private let domainId: String
    private let domainIdentifier: String
    private let store: ExtensionStoring
    private let client: DriveListing
    private let budget: SearchBudgetKeeper
    private let counters: SearchCounting
    private let sleeper: Sleeping
    private let jitter: JitterSource
    private let debounceInterval: TimeInterval
    private let inserter: SearchItemInsert

    /// Guards the terminal flag **and every delivery**, so "no observer method is invoked after the
    /// flag is set" holds rather than merely being likely. Checking the flag and then delivering
    /// outside the lock leaves a window in which `invalidate` lands between the two, and a late
    /// callback into a discarded observer is the likely shape of a crash.
    private let deliveryLock = NSLock()
    private var terminated = false

    private let scheduleLock = NSLock()
    /// The tail of the run chain. A second `enumerateSearchResults` awaits the first rather than
    /// racing it — R8 is "at most one in-flight `files.list` per enumerator", and serialising is
    /// the only reading of that which still answers both calls.
    private var pending: Task<Void, Never>?
    /// Runs that have not finished, keyed so each can retire itself. `invalidate` cancels exactly
    /// these; a plain array would grow for the life of the enumerator, because a finished task is
    /// indistinguishable from a running one from the outside.
    private var outstanding: [UUID: Task<Void, Never>] = [:]

    public init(
        request: SearchRequest,
        domainId: String,
        domainIdentifier: String,
        store: ExtensionStoring,
        client: DriveListing,
        budget: SearchBudgetKeeper,
        counters: SearchCounting = NullSearchCounters(),
        sleeper: Sleeping = TaskSleeper(),
        jitter: JitterSource = SystemJitter(),
        debounceInterval: TimeInterval = SearchSession.defaultDebounceInterval
    ) {
        self.request = request
        self.domainId = domainId
        self.domainIdentifier = domainIdentifier
        self.store = store
        self.client = client
        self.budget = budget
        self.counters = counters
        self.sleeper = sleeper
        self.jitter = jitter
        self.debounceInterval = debounceInterval
        self.inserter = SearchItemInsert(domainId: domainId, store: store)
    }

    /// A3 — the debounce, and the only coalescing on this path. The system hands out a new
    /// enumerator per query string and invalidates the previous one (the header documents
    /// `invalidate` on query change); nothing describes a pre-extension coalescing window. Without
    /// this, every character the user types is 100 quota units.
    public static let defaultDebounceInterval: TimeInterval = 0.25

    /// Schedules one page. Returns immediately; the returned task is the handle a caller can await.
    @discardableResult
    public func enumerate(for sink: SearchResultSink, startingAt page: Data?) -> Task<Void, Never> {
        let id = UUID()
        scheduleLock.lock()
        let previous = pending
        let task = Task { [weak self] in
            await previous?.value
            await self?.run(sink: sink, startingAt: page)
            self?.retire(id)
        }
        pending = task
        outstanding[id] = task
        scheduleLock.unlock()
        return task
    }

    private func retire(_ id: UUID) {
        scheduleLock.lock()
        outstanding[id] = nil
        scheduleLock.unlock()
    }

    /// R14 — the user changed their query, or the system is done with this enumerator.
    ///
    /// Two things happen and both are load-bearing: the terminal flag stops any delivery already on
    /// its way, and the outstanding tasks are cancelled so the in-flight `URLSession` request is
    /// actually abandoned rather than merely ignored.
    public func invalidate() {
        deliveryLock.lock()
        terminated = true
        deliveryLock.unlock()

        scheduleLock.lock()
        let tasks = outstanding.values
        outstanding = [:]
        pending = nil
        scheduleLock.unlock()
        for task in tasks { task.cancel() }
    }

    public var isTerminated: Bool {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        return terminated
    }

    // MARK: - One page

    private func run(sink: SearchResultSink, startingAt page: Data?) async {
        guard !isTerminated else { return }

        // The observer's bound is read once per enumeration and is the crash. A bound of zero
        // leaves no delivery that is not fatal, so the honest answer is an empty page — and one
        // that spends no quota, because there is nothing that could be shown.
        let maximumResultsPerPage = sink.maximumResultsPerPage
        guard maximumResultsPerPage > 0 else {
            finish(sink: sink, upTo: nil)
            return
        }

        // R7 — a query below the minimum, or one that cannot be represented, ends here without a
        // request. Zero results, no quota.
        guard case let .expression(expression) = SearchQuery.translate(request.query) else {
            finish(sink: sink, upTo: nil)
            return
        }

        do {
            try await sleeper.sleep(debounceInterval)
        } catch {
            // Cancelled mid-debounce: the query moved on before it cost anything.
            return
        }
        guard !Task.isCancelled, !isTerminated else { return }

        let isFirstPage = page == nil || PageCursor.isInitialPage(page!)
        let pageToken = SearchPageCursor.driveToken(from: page, domainId: domainId, store: store)
        let driveRequest = DriveSearchRequest(
            query: expression,
            pageSize: SearchPage.drivePageSize(
                maximumResultsPerPage: maximumResultsPerPage,
                desiredNumberOfResults: request.desiredNumberOfResults
            ),
            pageToken: pageToken
        )

        let outcome = await fetch(driveRequest, isFirstPage: isFirstPage)
        guard !Task.isCancelled, !isTerminated else { return }

        switch outcome {
        case let .page(drivePage):
            deliver(drivePage, to: sink, maximumResultsPerPage: maximumResultsPerPage)
        case .emptyPage:
            // R18 — rate limiting, an exhausted budget and a transient failure are **normal
            // operation**, not faults (`DESIGN.md`). The page ends with no results and no error:
            // `finishEnumerating(error:)` would stop the system asking for further pages, and the
            // header is explicit that it does not retry.
            finish(sink: sink, upTo: nil)
        case let .failed(error):
            // R19 — only an authorisation failure reaches the observer as an error, and the search
            // path neither prompts nor writes to the credential store. Re-auth is SCR-0002's path,
            // reached by the user.
            finish(sink: sink, error: error)
        }
    }

    private enum Outcome {
        case page(DriveFileListPage)
        case emptyPage
        case failed(Error)
    }

    private func fetch(_ driveRequest: DriveSearchRequest, isFirstPage: Bool) async -> Outcome {
        var attempt = 0
        while true {
            // R17 — the budget is checked before the call, not after. An empty bucket finishes the
            // page with no results rather than queueing: a queued search is answered after the user
            // has moved on, having spent the quota anyway.
            guard budget.consume() else {
                counters.increment(.searchBudgetExhausted)
                return .emptyPage
            }
            counters.increment(.searchQuotaUnits, by: Int64(SearchBudget.filesListUnits))
            if isFirstPage, attempt == 0 { counters.increment(.searchQueries) }

            do {
                let page = try await client.searchFiles(driveRequest)
                if page.incompleteSearch {
                    // Drive warns that it could not search the whole corpus. The page is still
                    // delivered — partial results beat none — and it is **not** retried against a
                    // narrower `corpora`, which would search a different tree from the one Finder
                    // shows.
                    counters.increment(.searchIncomplete)
                }
                return .page(page)
            } catch let failure as DriveFailure {
                switch failure {
                case .rateLimited:
                    guard attempt == 0 else {
                        counters.increment(.searchRateLimited)
                        return .emptyPage
                    }
                    // SCR-0005 clause 23's backoff, capped at the remaining debounce window: a
                    // longer wait outlives the query the user is still typing.
                    let delay = min(
                        DriveBackoff().delay(forAttempt: attempt, jitter: jitter),
                        debounceInterval
                    )
                    do { try await sleeper.sleep(delay) } catch { return .emptyPage }
                    if Task.isCancelled || isTerminated { return .emptyPage }
                    attempt += 1
                    continue
                case .authorizationFailed:
                    return .failed(Self.notAuthenticated)
                case .pageTokenRejected, .transient:
                    counters.increment(.searchFailed)
                    return .emptyPage
                }
            } catch let error as AuthError {
                // The token provider refused before the request left the process — no credential,
                // an expired one, or an account latched out of refresh.
                _ = error
                return .failed(Self.notAuthenticated)
            } catch {
                if Task.isCancelled { return .emptyPage }
                counters.increment(.searchFailed)
                return .emptyPage
            }
        }
    }

    private func deliver(
        _ drivePage: DriveFileListPage,
        to sink: SearchResultSink,
        maximumResultsPerPage: Int
    ) {
        var hits: [SearchHit] = []
        hits.reserveCapacity(drivePage.files.count)
        for file in drivePage.files {
            guard let hit = SearchHit.make(from: file, domainIdentifier: domainIdentifier) else {
                continue
            }
            // R16 — an identifier the local store has never seen is inserted so `item(for:)` can
            // resolve it. A row that is already there is left byte-identical.
            inserter.insertIfAbsent(file)
            hits.append(hit)
        }

        for batch in SearchPage.deliveryBatches(hits, maximumResultsPerPage: maximumResultsPerPage) {
            guard deliverIfLive(batch, to: sink) else { return }
        }

        guard let nextToken = drivePage.nextPageToken, !nextToken.isEmpty else {
            // R12 — no `nextPageToken` means the enumeration is done.
            finish(sink: sink, upTo: nil)
            return
        }
        switch SearchPageCursor.encode(driveToken: nextToken, domainId: domainId, store: store) {
        case let .page(data):
            finish(sink: sink, upTo: data)
        case .couldNotPersist:
            // R25 — the only path that ends a healthy search early, and it is counted so the
            // truncated result set is attributable rather than mysterious.
            counters.increment(.searchPageTruncated)
            finish(sink: sink, upTo: nil)
        }
    }

    // MARK: - Delivery, under the terminal flag

    @discardableResult
    private func deliverIfLive(_ hits: [SearchHit], to sink: SearchResultSink) -> Bool {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        guard !terminated else { return false }
        sink.deliver(hits)
        return true
    }

    private func finish(sink: SearchResultSink, upTo page: Data?) {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        guard !terminated else { return }
        sink.finishEnumerating(upTo: page)
    }

    private func finish(sink: SearchResultSink, error: Error) {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        guard !terminated else { return }
        sink.finishEnumerating(error: error)
    }

    /// R19's one error. `FileProvider` is imported for this constant and for nothing else — the
    /// seam this file sits behind is about the *observer*, which is macOS 26+ and cannot be driven
    /// from `swift test`; `NSFileProviderError` is macOS 11+ and its raw value is not something to
    /// hardcode.
    static let notAuthenticated = NSError(
        domain: NSFileProviderErrorDomain,
        code: NSFileProviderError.notAuthenticated.rawValue,
        userInfo: [
            NSLocalizedDescriptionKey: "Scrim needs you to sign in to this account again."
        ]
    )
}
