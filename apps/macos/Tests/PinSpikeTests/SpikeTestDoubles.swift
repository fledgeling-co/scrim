import Foundation
import XCTest

@testable import PinSpike

#if SCRIM_PIN_SPIKE

    // MARK: - Manifests

    /// Builds a manifest **through the decoder**, because that is the only route
    /// `SpikeCorpusManifest` has. A test that could construct one memberwise would be testing a type
    /// that does not exist in the target.
    enum ManifestFixture {
        struct Spec {
            var root = "root"
            var folders: [String] = []
            var blobs: [String] = []
            var workspaceNative: [String] = []
            var byteSizes: [String: Int64] = [:]
            var parents: [String: String] = [:]
            var maximumDepth = 0
        }

        static func json(_ spec: Spec) -> Data {
            let object: [String: Any] = [
                "schemaVersion": 1,
                "rootIdentifier": spec.root,
                "blobIdentifiers": spec.blobs,
                "folderIdentifiers": spec.folders.contains(spec.root)
                    ? spec.folders : [spec.root] + spec.folders,
                "workspaceNativeIdentifiers": spec.workspaceNative,
                "byteSizes": spec.byteSizes.mapValues { NSNumber(value: $0) },
                "parents": spec.parents,
                "maximumDepth": spec.maximumDepth,
            ]
            return try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        }

        static func make(_ spec: Spec) throws -> SpikeCorpusManifest {
            try SpikeCorpusManifest.load(data: json(spec))
        }

        /// A tree that clears AC1's floors: `blobs` files at depth `depth`, one folder per level.
        static func clearingFloors(
            blobs blobCount: Int = 10_000,
            depth: Int = 8,
            byteSize: Int64 = 4_096,
            workspaceNative: Int = 0
        ) throws -> SpikeCorpusManifest {
            var spec = Spec()
            var folders: [String] = []
            var parents: [String: String] = [:]
            var previous = spec.root
            for level in 1...depth {
                let folder = "folder-\(level)"
                folders.append(folder)
                parents[folder] = previous
                previous = folder
            }
            var sizes: [String: Int64] = [:]
            var blobs: [String] = []
            for index in 0..<blobCount {
                let blob = "blob-\(index)"
                blobs.append(blob)
                parents[blob] = folders[index % folders.count]
                sizes[blob] = byteSize
            }
            var natives: [String] = []
            for index in 0..<workspaceNative {
                let native = "doc-\(index)"
                natives.append(native)
                parents[native] = folders[index % folders.count]
            }
            spec.folders = folders
            spec.blobs = blobs
            spec.workspaceNative = natives
            spec.byteSizes = sizes
            spec.parents = parents
            // Derived rather than asserted, using the manifest's own rule — a blob hangs one level
            // below the deepest folder, so a hand-written figure here would only ever be the
            // fixture disagreeing with the type under test.
            spec.maximumDepth = SpikeCorpusManifest.deriveMaximumDepth(
                parents: parents,
                root: spec.root
            )
            return try make(spec)
        }
    }

    // MARK: - Recording seams

    /// Records every download request and can be told to fail. Arm A is handed one in the tests
    /// that assert it issues nothing, so "zero" is an observed count rather than an absence of
    /// wiring.
    final class RecordingDownloadRequester: SpikeDownloadRequesting, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var requested: [String] = []
        var failure: (@Sendable (String) -> Error?)?

        func requestDownload(identifier: String) async throws {
            lock.withLock { requested.append(identifier) }
            if let error = failure?(identifier) { throw error }
        }
    }

    final class StubEvicter: SpikeEvicting, @unchecked Sendable {
        var error: Error?
        private let lock = NSLock()
        private(set) var evicted: [String] = []

        init(error: Error? = nil) { self.error = error }

        func evict(identifier: String) async throws {
            lock.withLock { evicted.append(identifier) }
            if let error { throw error }
        }
    }

    /// A materialized set the test controls outright. This is the system's account in the
    /// harness — every assertion about "materialized" resolves here rather than against a store.
    final class StubMaterializedSet: SpikeMaterializedSetObserving, @unchecked Sendable {
        private let lock = NSLock()
        private var identifiers: Set<String>
        var error: Error?
        var clock: @Sendable () -> Date = { Date() }

        init(identifiers: Set<String> = [], error: Error? = nil) {
            self.identifiers = identifiers
            self.error = error
        }

        func set(_ next: Set<String>) { lock.withLock { identifiers = next } }
        func add(_ next: Set<String>) { lock.withLock { identifiers.formUnion(next) } }

        func observeMaterializedSet(
            scope: Set<String>
        ) async throws -> SpikeMaterializedObservation {
            if let error { throw error }
            let snapshot = lock.withLock { identifiers }
            return SpikeMaterializedObservation(
                identifiers: snapshot.intersection(scope),
                observedAt: clock()
            )
        }
    }

    /// Serves pages the test supplies, and records whether anything asked for an export.
    final class StubLister: SpikeFolderEnumerating, @unchecked Sendable {
        private let lock = NSLock()
        var pages: [String: [SpikeListingPage]] = [:]
        private(set) var requestedExports: [String] = []
        private(set) var listed: [String] = []
        var error: Error?

        func listChildren(of identifier: String, pageToken: String?) async throws
            -> SpikeListingPage
        {
            if let error { throw error }
            return lock.withLock {
                listed.append(identifier)
                guard var queue = pages[identifier], !queue.isEmpty else {
                    return SpikeListingPage(items: [])
                }
                let next = queue.removeFirst()
                pages[identifier] = queue
                return next
            }
        }

        /// R10/AC10 — the transport that would perform an export. Nothing may call it.
        func exportFile(_ identifier: String) {
            lock.withLock { requestedExports.append(identifier) }
        }
    }

    /// Streams from disk without ever holding the body, so AC12's measurement is of Arm B's path
    /// rather than of a double that cheats in the same direction.
    final class RecordingStreamer: SpikeContentStreaming, @unchecked Sendable {
        private let underlying = SpikeStreamingDownloader()
        private let lock = NSLock()
        private(set) var streamed: [URL] = []
        var override: (@Sendable (SpikeStreamRequest) -> SpikeStreamResult)?

        func stream(_ request: SpikeStreamRequest, to destination: URL) async throws
            -> SpikeStreamResult
        {
            lock.withLock { streamed.append(request.url) }
            if let override { return override(request) }
            return try await underlying.stream(request, to: destination)
        }
    }

    // MARK: - Helpers

    enum TempDirectory {
        static func make(_ testCase: XCTestCase) -> URL {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("pin-spike-\(UUID().uuidString)", isDirectory: true)
            try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            testCase.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
            return url
        }
    }

    /// Resident pages, same instrument as `SpikeFootprintSampler` and `MemoryCurveTests`.
    enum TestFootprint {
        static func residentBytes() -> Int64 { SpikeFootprintSampler.residentBytes() }
    }

    /// A start state the tests can bend one field at a time.
    func startState(
        folders: Int,
        blobs: Int,
        evictSucceeded: Bool = true,
        failure: String? = nil,
        expectedFolders: Int,
        at: Date = Date(timeIntervalSince1970: 1_000)
    ) -> SpikeStartState {
        SpikeStartState(
            sample: SpikeMaterializationSample(at: at, folders: folders, blobs: blobs),
            expectedFolders: expectedFolders,
            evictSucceeded: evictSucceeded,
            evictFailureDescription: failure,
            resetDuration: 12
        )
    }

    /// A footprint series dense enough to clear AC13, so a test bending another field does not
    /// trip on this one.
    func denseFootprint(
        seconds: Int = 30,
        peak: Int64 = 12_000_000,
        session: String = "s1",
        from start: Date = Date(timeIntervalSince1970: 1_000)
    ) -> SpikeFootprintCoverage {
        let samples = (0..<seconds).map { index in
            SpikeFootprintSample(
                at: start.addingTimeInterval(Double(index)),
                physFootprintBytes: index == seconds / 2 ? peak : 1_000_000,
                sequence: index,
                sessionID: session
            )
        }
        return SpikeFootprintCoverage.from(samples: samples)
    }

#endif
