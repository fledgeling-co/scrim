import Foundation
import XCTest

@testable import SyncStore

/// Shared scaffolding for the [SPM] lane.
///
/// Every store here is built over a temp directory through `DirectoryAppGroupLocator`, so
/// `swift test` needs no signing. That is also the honest limit of this lane: an SPM test process
/// is **not sandboxed and not App-Group-entitled**, so nothing measured here settles the
/// sandbox-mediated question the R1 spike exists for (`claude-local.md` §1.3, spec Assumption 4).
enum StoreTestSupport {
    /// A fresh temp directory, removed when the test tears down.
    static func makeTemporaryDirectory(_ function: StaticString = #function) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncStoreTests", isDirectory: true)
            .appendingPathComponent("\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func remove(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The SPM build-products directory — where `SyncStoreSpikeHelper` is written.
    ///
    /// The xctest bundle sits alongside the helper executable, so the bundle's parent is the
    /// products directory for whatever configuration the suite was built in.
    static var buildProductsDirectory: URL {
        Bundle(for: BundleLocatingToken.self).bundleURL.deletingLastPathComponent()
    }

    static var spikeHelperURL: URL {
        buildProductsDirectory.appendingPathComponent("SyncStoreSpikeHelper", isDirectory: false)
    }

    /// Runs the multi-process fixture and returns its exit status and stdout.
    @discardableResult
    static func runHelper(
        _ arguments: [String],
        timeout: TimeInterval = 120
    ) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = spikeHelperURL
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()

        // Read before waiting so a chatty helper cannot deadlock on a full pipe buffer.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Launches the fixture and returns once it has written `readyFile`, so a `SIGKILL` lands at a
    /// point the test knows the process has reached (AC3's deterministic kill point).
    static func launchHelperUntilReady(
        _ arguments: [String],
        readyFile: URL,
        timeout: TimeInterval = 30
    ) throws -> Process {
        let process = Process()
        process.executableURL = spikeHelperURL
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: readyFile.path) { return process }
            if !process.isRunning {
                throw HelperError.exitedBeforeReady(status: process.terminationStatus)
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        process.terminate()
        throw HelperError.timedOutWaitingForReady
    }

    enum HelperError: Error, CustomStringConvertible {
        case exitedBeforeReady(status: Int32)
        case timedOutWaitingForReady

        var description: String {
            switch self {
            case let .exitedBeforeReady(status):
                return "spike helper exited with \(status) before signalling readiness"
            case .timedOutWaitingForReady:
                return "spike helper never signalled readiness"
            }
        }
    }

    /// Repo-root-relative path, derived from this file's own location rather than the working
    /// directory, which `swift test` does not guarantee.
    static func repositoryFile(_ relativePath: String) -> URL {
        // .../apps/macos/Tests/SyncStoreTests/StoreTestSupport.swift
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url = url.deletingLastPathComponent() }  // -> repo root
        return url.appendingPathComponent(relativePath)
    }
}

/// Only exists so `Bundle(for:)` can find the test bundle.
private final class BundleLocatingToken {}

/// A store pair over one directory, torn down together.
final class StoreFixture {
    let directory: URL
    let clock: MutableClock
    private(set) var extensionStore: ExtensionStore!
    private(set) var hostStore: HostStore!

    init(
        directory: URL,
        clock: MutableClock = MutableClock(),
        quiescenceInterval: TimeInterval = StoreTuning.quiescenceInterval,
        openHost: Bool = true
    ) throws {
        self.directory = directory
        self.clock = clock
        // A per-fixture notification name keeps concurrently running tests from waking each
        // other's observers — Darwin notification names are a machine-global namespace.
        let notificationName = "app.scrim.syncstore.test.\(UUID().uuidString)"
        self.extensionStore = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            clock: clock,
            notificationName: notificationName,
            quiescenceInterval: quiescenceInterval
        )
        if openHost {
            self.hostStore = try HostStore.open(
                locator: DirectoryAppGroupLocator(directory: directory),
                clock: clock,
                notificationName: notificationName,
                quiescenceInterval: quiescenceInterval
            )
        }
    }

    func close() {
        extensionStore?.close()
        hostStore?.close()
        extensionStore = nil
        hostStore = nil
    }

    deinit { close() }
}

/// Base class that hands every test a temp directory and removes it afterwards.
class StoreTestCase: XCTestCase {
    private(set) var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = try StoreTestSupport.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        if let directory { StoreTestSupport.remove(directory) }
        directory = nil
        try super.tearDownWithError()
    }

    func makeFixture(
        quiescenceInterval: TimeInterval = StoreTuning.quiescenceInterval,
        clock: MutableClock = MutableClock()
    ) throws -> StoreFixture {
        try StoreFixture(
            directory: directory,
            clock: clock,
            quiescenceInterval: quiescenceInterval
        )
    }
}
