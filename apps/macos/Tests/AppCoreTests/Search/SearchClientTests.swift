import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore
@testable import FileProviderExtension

/// R5, R23 and AC15 — the request that actually goes out, and the enumerator handed back.
///
/// The wire assertions run through the shipping `DriveClient` over a recording HTTP double rather
/// than through a `DriveListing` stub, because the whole of R5 is *which query parameters were
/// sent*. A stub cannot be wrong about them.
final class SearchClientTests: XCTestCase {
    private func makeClient(
        http: StubHTTPClient,
        token: String = "token-a"
    ) -> DriveClient {
        DriveClient(http: http, accessToken: { token })
    }

    private static let emptyPage = Data(#"{"files":[]}"#.utf8)

    private func queryItems(_ request: HTTPRequest) throws -> [String: String] {
        let components = try XCTUnwrap(
            URLComponents(url: request.url, resolvingAgainstBaseURL: false)
        )
        var values: [String: String] = [:]
        for item in components.queryItems ?? [] { values[item.name] = item.value }
        return values
    }

    // MARK: - R5 — the corpus, and the field mask

    func testASearchRequestCarriesTheWholeCorpusTheDomainEnumerates() async throws {
        let http = StubHTTPClient([.response(status: 200, body: Self.emptyPage)])
        _ = try await makeClient(http: http).searchFiles(
            DriveSearchRequest(query: "(name contains 'a' or fullText contains 'a') and trashed = false", pageSize: 25)
        )

        let query = try queryItems(try XCTUnwrap(http.recordedRequests.first))
        XCTAssertEqual(
            query["corpora"],
            "allDrives",
            """
            Drive defaults corpora to `user`, which is not the tree Finder shows: it returns \
            Shared-with-me files that have no Finder location at all, and misses files the user \
            can already see inside a shared drive.
            """
        )
        XCTAssertEqual(query["spaces"], "drive")
        XCTAssertEqual(query["supportsAllDrives"], "true")
        XCTAssertEqual(query["includeItemsFromAllDrives"], "true")
        XCTAssertEqual(query["pageSize"], "25")
        XCTAssertEqual(
            query["q"],
            "(name contains 'a' or fullText contains 'a') and trashed = false",
            "the q expression goes out exactly as the translator built it"
        )
    }

    func testASearchSendsTheSharedFieldMaskRatherThanANarrowerOne() async throws {
        let http = StubHTTPClient([.response(status: 200, body: Self.emptyPage)])
        _ = try await makeClient(http: http).searchFiles(
            DriveSearchRequest(query: "x", pageSize: 10)
        )
        let query = try queryItems(try XCTUnwrap(http.recordedRequests.first))

        XCTAssertEqual(
            query["fields"],
            DriveFieldMask.filesList,
            """
            This call's results are persisted (R16), and the mask needed to *resolve* an item is \
            short for *storing* one. Without resourceKey, shared/ownedByMe and the three thumbnail \
            fields, every search-inserted row reads as "no thumbnail" to SCR-0012 and "not shared" \
            to SCR-0009 — with every criterion in all three specs green.
            """
        )
        for field in [
            "resourceKey", "shared", "ownedByMe", "thumbnailLink", "thumbnailVersion",
            "hasThumbnail", "nextPageToken", "incompleteSearch",
        ] {
            XCTAssertTrue(query["fields"]?.contains(field) == true, "the mask must carry \(field)")
        }
    }

    func testThePageSizeIsClampedIntoDrivesRange() async throws {
        let http = StubHTTPClient([
            .response(status: 200, body: Self.emptyPage),
            .response(status: 200, body: Self.emptyPage),
        ])
        let client = makeClient(http: http)
        _ = try await client.searchFiles(DriveSearchRequest(query: "x", pageSize: 5_000))
        _ = try await client.searchFiles(DriveSearchRequest(query: "x", pageSize: 0))

        XCTAssertEqual(try queryItems(http.recordedRequests[0])["pageSize"], "1000")
        XCTAssertEqual(
            try queryItems(http.recordedRequests[1])["pageSize"],
            "1",
            "Drive rejects a non-positive pageSize outright"
        )
    }

    // MARK: - R23 — the credential is the requesting domain's

    func testEachDomainsSearchCarriesItsOwnBearerTokenAndNoOthers() async throws {
        let httpA = StubHTTPClient([.response(status: 200, body: Self.emptyPage)])
        let httpB = StubHTTPClient([.response(status: 200, body: Self.emptyPage)])
        _ = try await makeClient(http: httpA, token: "token-a")
            .searchFiles(DriveSearchRequest(query: "x", pageSize: 10))
        _ = try await makeClient(http: httpB, token: "token-b")
            .searchFiles(DriveSearchRequest(query: "x", pageSize: 10))

        XCTAssertEqual(
            httpA.recordedRequests.first?.headers["Authorization"],
            "Bearer token-a"
        )
        XCTAssertEqual(
            httpB.recordedRequests.first?.headers["Authorization"],
            "Bearer token-b",
            "account scoping is not expressible in q= — the credential is what confines results to the right account"
        )
        XCTAssertFalse(
            httpB.recordedRequests.contains { $0.headers["Authorization"] == "Bearer token-a" },
            "no request may carry another domain's token"
        )
    }

    func testARateLimitedSearchClassifiesAsRateLimitedRatherThanUnreachable() async throws {
        let body = Data(
            #"{"error":{"code":403,"message":"Rate Limit Exceeded","errors":[{"reason":"userRateLimitExceeded"}]}}"#
                .utf8
        )
        let http = StubHTTPClient([.response(status: 403, body: body)])
        do {
            _ = try await makeClient(http: http)
                .searchFiles(DriveSearchRequest(query: "x", pageSize: 10))
            XCTFail("a 403 userRateLimitExceeded must throw")
        } catch let failure as DriveFailure {
            guard case .rateLimited = failure else {
                return XCTFail("expected rateLimited, got \(failure)")
            }
        }
    }
}

/// AC15 and R1/R2 — the principal class's search surface.
///
/// These run only on a macOS 26 host. The conformance is a compile-time fact at every deployment
/// target — the gated form type-checks clean at `-target arm64-apple-macosx14.0` — and only its
/// runtime availability is observable, which is why R2 is stated as behaviour and checked by hand
/// on a 14/15 machine.
final class SearchExtensionSurfaceTests: XCTestCase {
    func testTheEnumeratorIsReturnedWithoutIssuingAnyDriveCall() throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip(
                "NSFileProviderSearching is macOS 26+; on this host the conformance is not live."
            )
        }
        let made = try SearchFixtures.makeStore()
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
        }
        let client = RecordingDriveClient()
        let extensionInstance = FileProviderExtension(
            domain: NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(rawValue: SearchFixtures.domainIdentifier),
                displayName: "luke@rhodes.gg"
            ),
            services: EnumerationServices(
                domainId: SearchFixtures.domainId,
                domainIdentifier: SearchFixtures.domainIdentifier,
                store: made.store,
                client: client
            )
        )

        let enumerator = extensionInstance.searchEnumerator(
            for: StubStringSearchRequest(query: "report q3", desiredNumberOfResults: 50)
        )

        XCTAssertTrue(enumerator is DriveSearchEnumerator)
        XCTAssertEqual(
            client.snapshot().searchRequests.count,
            0,
            "R4 — the call returns an enumerator and performs no network work"
        )
        enumerator.invalidate()
    }

    func testAnExtensionWithNoAccountReportsNotAuthenticatedRatherThanAnEmptyDrive() throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip("NSFileProviderSearching is macOS 26+.")
        }
        let extensionInstance = FileProviderExtension(
            domain: NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(rawValue: SearchFixtures.domainIdentifier),
                displayName: "luke@rhodes.gg"
            ),
            services: nil
        )
        let enumerator = extensionInstance.searchEnumerator(
            for: StubStringSearchRequest(query: "report q3", desiredNumberOfResults: 0)
        )
        let observer = RecordingSearchObserver()
        enumerator.enumerateSearchResults(for: observer, startingAt: nil)

        let error = try XCTUnwrap(observer.errors.first as NSError?)
        XCTAssertEqual(error.code, NSFileProviderError.notAuthenticated.rawValue)
        XCTAssertTrue(
            observer.deliveries.isEmpty,
            "an empty result would be a claim about the user's Drive, and a wrong one"
        )
    }

    /// The framework's own bound is whatever Apple's number is; the adapter must read it rather
    /// than assume one. This is the only place a real observer's value is consulted.
    func testTheObserverAdapterReadsTheFrameworkBoundAndSlicesToIt() throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip("NSFileProviderSearchEnumerationObserver is macOS 26+.")
        }
        let observer = RecordingSearchObserver(maximumNumberOfResultsPerPage: 3)
        let sink = ObserverSink(observer: observer)
        XCTAssertEqual(sink.maximumResultsPerPage, 3)

        let hits = (1...3).map { index -> SearchHit in
            SearchHit(
                identifier: DriveItemIdentifier(
                    domainIdentifier: SearchFixtures.domainIdentifier,
                    driveId: nil,
                    fileId: "f\(index)"
                )!,
                filename: "f\(index).bin",
                creationDate: nil,
                contentModificationDate: nil,
                lastUsedDate: nil,
                contentType: .data,
                documentSize: 10
            )
        }
        sink.deliver(hits)
        sink.finishEnumerating(upTo: Data([0x01, 0x02]))

        XCTAssertEqual(observer.deliveries.map(\.count), [3])
        XCTAssertEqual(
            observer.deliveries.first?.first?.itemIdentifier.rawValue,
            "gdrive:\(SearchFixtures.domainIdentifier):myDrive:f1"
        )
        XCTAssertEqual(observer.finishedPages.first??.rawValue, Data([0x01, 0x02]))
    }
}

/// `NSFileProviderStringSearchRequest`'s properties are readonly and it has no public initialiser
/// that sets them, so the stub overrides them.
@available(macOS 26.0, *)
final class StubStringSearchRequest: NSFileProviderStringSearchRequest {
    private let stubbedQuery: String
    private let stubbedDesired: Int

    init(query: String, desiredNumberOfResults: Int) {
        self.stubbedQuery = query
        self.stubbedDesired = desiredNumberOfResults
        super.init()
    }

    override var query: String { stubbedQuery }
    override var desiredNumberOfResults: Int { stubbedDesired }
}

@available(macOS 26.0, *)
final class RecordingSearchObserver: NSObject, NSFileProviderSearchEnumerationObserver,
    @unchecked Sendable
{
    private let lock = NSLock()
    private(set) var deliveries: [[NSFileProviderSearchResult]] = []
    private(set) var finishedPages: [NSFileProviderPage?] = []
    private(set) var errors: [Error] = []
    private let bound: Int

    init(maximumNumberOfResultsPerPage: Int = 100) {
        self.bound = maximumNumberOfResultsPerPage
        super.init()
    }

    var maximumNumberOfResultsPerPage: Int { bound }

    func didEnumerate(_ searchResults: [NSFileProviderSearchResult]) {
        lock.lock()
        deliveries.append(searchResults)
        lock.unlock()
    }

    func finishEnumerating(upTo nextPage: NSFileProviderPage?) {
        lock.lock()
        finishedPages.append(nextPage)
        lock.unlock()
    }

    func finishEnumeratingWithError(_ error: Error) {
        lock.lock()
        errors.append(error)
        lock.unlock()
    }
}
