#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore
    import XCTest

    @testable import AppCore
    @testable import FileProviderExtension

    /// The principal class's one item method.
    ///
    /// It is thin on purpose — the enumerators live in `AppCore` so this suite can drive them — but
    /// "thin" is exactly how a method ends up wired to nothing, so the routing itself is asserted.
    final class ExtensionEnumeratorWiringTests: XCTestCase {
        private var store: ExtensionStore!
        private var directory: URL!

        override func setUpWithError() throws {
            try super.setUpWithError()
            let made = try EnumerationFixtures.makeStore()
            store = made.store
            directory = made.directory
        }

        override func tearDownWithError() throws {
            store?.close()
            if let directory { try? FileManager.default.removeItem(at: directory) }
            store = nil
            directory = nil
            try super.tearDownWithError()
        }

        private var domain: NSFileProviderDomain {
            NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(EnumerationFixtures.domainIdentifier),
                displayName: "Scrim Test"
            )
        }

        func testTheExtensionRoutesEveryContainerToItsEnumerator() throws {
            let extensionInstance = FileProviderExtension(
                domain: domain,
                services: EnumerationServices(
                    domainId: EnumerationFixtures.domainId,
                    domainIdentifier: EnumerationFixtures.domainIdentifier,
                    store: store,
                    client: RecordingDriveClient()
                )
            )
            let request = NSFileProviderRequest()

            XCTAssertTrue(
                try extensionInstance.enumerator(for: .rootContainer, request: request)
                    is RootEnumerator
            )
            XCTAssertTrue(
                try extensionInstance.enumerator(for: .workingSet, request: request)
                    is WorkingSetEnumerator
            )
            XCTAssertTrue(
                try extensionInstance.enumerator(for: .trashContainer, request: request)
                    is TrashEnumerator
            )
        }

        /// With no account resolved for the domain there is nothing to enumerate, and the honest
        /// answer is `notAuthenticated` — **never** an empty enumerator, which would tell Finder
        /// the user's Drive is empty. That is a claim about their data, and a wrong one.
        func testAnUnconfiguredExtensionRefusesRatherThanReportingAnEmptyDrive() {
            let extensionInstance = FileProviderExtension(domain: domain)
            XCTAssertThrowsError(
                try extensionInstance.enumerator(for: .rootContainer, request: NSFileProviderRequest())
            ) { error in
                XCTAssertEqual(
                    (error as NSError).code,
                    NSFileProviderError.notAuthenticated.rawValue
                )
            }
        }
    }
#endif
