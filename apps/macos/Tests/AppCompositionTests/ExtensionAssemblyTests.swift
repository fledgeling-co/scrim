import AppComposition
import AppCore
import FileProvider
import SyncStore
import XCTest

@testable import FileProviderExtension

/// SCR-0020 AC3 — `init(domain:)`'s two arms.
///
/// The tested body is the designated initialiser `init(domain:)` delegates to; the one line it
/// does not run is `loops?.start()`, which is deliberately last. The production path additionally
/// opens the App Group container and reads the client id from `Bundle.main`, neither of which an
/// SPM test process has — that half is device-gated and named in `DeviceLaneTests`.
final class ExtensionAssemblyTests: CompositionTestCase {
    private func openStore() throws -> ExtensionStore {
        try ExtensionStore.open(locator: DirectoryAppGroupLocator(directory: directory))
    }

    private func writeRecord() throws {
        let host = try HostStore.open(locator: DirectoryAppGroupLocator(directory: directory))
        defer { host.close() }
        try StoreAccountRecords(reader: host, writer: host).upsert(ExtensionAssemblyFixtures.record)
    }

    private func assemble(store: ExtensionStore) -> AssembledExtension? {
        ExtensionAssembly.assemble(
            domain: ExtensionAssemblyFixtures.domain,
            store: store,
            clientID: ExtensionAssemblyFixtures.clientID,
            containerURL: directory,
            stagingDirectory: { self.directory }
        )
    }

    /// The signed-in arm: a record whose `domain_identifier` matches the domain this instance was
    /// constructed for yields a whole graph. This is what nineteen merged items were waiting for.
    func testAMatchingRecordAssemblesEveryDependency() throws {
        try writeRecord()
        let store = try openStore()
        defer { store.close() }

        let assembled = try XCTUnwrap(assemble(store: store))
        let ext = FileProviderExtension(
            domain: ExtensionAssemblyFixtures.domain,
            assembled: assembled
        )

        XCTAssertNotNil(ext.assembledServices)
        XCTAssertNotNil(ext.assembledContentFetcher)
        XCTAssertNotNil(ext.assembledLocalChanges)
        XCTAssertNotNil(ext.assembledThumbnails)
    }

    /// The no-record arm, which is today's behaviour and must not regress: every dependency stays
    /// nil, and every callback reports `notAuthenticated` rather than an empty Drive.
    func testAnEmptyStoreLeavesEveryDependencyNil() throws {
        let store = try openStore()
        defer { store.close() }

        XCTAssertNil(assemble(store: store), "an empty store must not assemble a graph")

        let ext = FileProviderExtension(domain: ExtensionAssemblyFixtures.domain, assembled: nil)
        XCTAssertNil(ext.assembledServices)
        XCTAssertNil(ext.assembledContentFetcher)
        XCTAssertNil(ext.assembledLocalChanges)
        XCTAssertNil(ext.assembledThumbnails)
    }

    /// The three callbacks that report through an error, byte for byte as they did before this
    /// item: `NSFileProviderErrorDomain` / `notAuthenticated`.
    func testTheNoRecordArmStillReportsNotAuthenticated() throws {
        let ext = FileProviderExtension(domain: ExtensionAssemblyFixtures.domain, assembled: nil)

        XCTAssertThrowsError(
            try ext.enumerator(for: .rootContainer, request: NSFileProviderRequest())
        ) { error in
            XCTAssertEqual((error as NSError).domain, NSFileProviderErrorDomain)
            XCTAssertEqual(
                (error as NSError).code,
                NSFileProviderError.notAuthenticated.rawValue
            )
        }

        let fetched = expectation(description: "fetchContents completes")
        _ = ext.fetchContents(
            for: NSFileProviderItemIdentifier("anything"),
            version: nil,
            request: NSFileProviderRequest()
        ) { url, item, error in
            XCTAssertNil(url)
            XCTAssertNil(item)
            XCTAssertEqual((error as? NSError)?.code, NSFileProviderError.notAuthenticated.rawValue)
            fetched.fulfill()
        }

        let thumbnailed = expectation(description: "fetchThumbnails completes")
        _ = ext.fetchThumbnails(
            for: [NSFileProviderItemIdentifier("anything")],
            requestedSize: CGSize(width: 64, height: 64),
            perThumbnailCompletionHandler: { _, _, _ in }
        ) { error in
            XCTAssertEqual((error as? NSError)?.code, NSFileProviderError.notAuthenticated.rawValue)
            thumbnailed.fulfill()
        }

        wait(for: [fetched, thumbnailed], timeout: 5)
    }

    /// A record for a *different* domain must not be adopted. One extension instance exists per
    /// registered domain, and resolving the wrong one mounts one account's Drive under another
    /// account's Finder location.
    func testARecordForAnotherDomainIsNotAdopted() throws {
        let host = try HostStore.open(locator: DirectoryAppGroupLocator(directory: directory))
        var other = ExtensionAssemblyFixtures.record
        other.domainIdentifier = DomainIdentifier(rawValue: "another-domain")!
        try StoreAccountRecords(reader: host, writer: host).upsert(other)
        host.close()

        let store = try openStore()
        defer { store.close() }
        XCTAssertNil(assemble(store: store))
    }
}
