import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Scaffolding for the SCR-0019 suite.
///
/// The doubles are recorders rather than stubs because most of what this feature has to be right
/// about is *which call it made and in what order*: the working-set signal's argument (R6), the
/// folder-before-child request order (R16/AC7), and that `materialized` is never written by the
/// fill (R13/AC8). A stub that answered correctly would hide every one of those.
enum PinFixtures {
    static let domainId = "domain-scr0019"
    static let domainIdentifier = "99999999-8888-7777-6666-555555555555"
    static let accountId = "account-scr0019"

    static func makeStore() throws -> (store: ExtensionStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0019Tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        return (store, directory)
    }

    static func folder(_ fileId: String, parentId: String? = "root") -> Item {
        Item(
            fileId: fileId,
            domainId: domainId,
            parentId: parentId,
            name: "\(fileId)",
            mimeType: DriveMimeType.folder,
            contentVersion: "cv-\(fileId)",
            metadataVersion: "mv-\(fileId)"
        )
    }

    static func blob(_ fileId: String, parentId: String? = "root", size: Int64? = 1_024) -> Item {
        Item(
            fileId: fileId,
            domainId: domainId,
            parentId: parentId,
            name: "\(fileId).bin",
            mimeType: DriveMimeType.binary,
            remoteSize: size,
            contentVersion: "cv-\(fileId)",
            metadataVersion: "mv-\(fileId)"
        )
    }

    static func workspaceDoc(_ fileId: String, parentId: String? = "root") -> Item {
        Item(
            fileId: fileId,
            domainId: domainId,
            parentId: parentId,
            name: "\(fileId)",
            mimeType: "application/vnd.google-apps.document",
            contentVersion: "cv-\(fileId)",
            metadataVersion: "mv-\(fileId)",
            isWorkspaceDoc: true
        )
    }

    static func identifier(_ fileId: String) -> String {
        DriveItemIdentifier(
            domainIdentifier: domainIdentifier,
            driveId: nil,
            fileId: fileId
        )!.rawValue
    }

    /// A2 — the committed manifest AC3–AC6 measure against.
    ///
    /// The totals below are **written out by hand**, not summed from the file list by the same
    /// code the assertions run. A test that computed its expected total with the code under test
    /// would assert that the code agrees with itself, which is the defect SCR-0015 R3 names.
    enum Manifest {
        /// `manifest-root/`
        ///   `a.bin`   4,000,000,000
        ///   `b.bin`     500,000,000
        ///   `notes`   (a Google Doc — no file to download)
        ///   `sub/`
        ///     `c.bin`   300,000,000
        static let root = "manifest-root"
        static let sub = "manifest-sub"

        /// 4,000,000,000 + 500,000,000 + 300,000,000, added by hand.
        static let byteTotal: Int64 = 4_800_000_000
        /// a.bin, b.bin, c.bin. Folders and the doc are not downloads.
        static let itemTotal = 3
        static let workspaceDocTotal = 1

        static let blobs: [(id: String, parent: String, size: Int64)] = [
            ("a.bin", root, 4_000_000_000),
            ("b.bin", root, 500_000_000),
            ("c.bin", sub, 300_000_000),
        ]

        static func seed(into store: ExtensionStore) throws {
            var rows: [Item] = [
                PinFixtures.folder(root, parentId: "root"),
                PinFixtures.folder(sub, parentId: root),
                PinFixtures.workspaceDoc("notes", parentId: root),
            ]
            rows.append(
                contentsOf: blobs.map {
                    PinFixtures.blob($0.id, parentId: $0.parent, size: $0.size)
                }
            )
            try store.upsertItems(rows)
        }

        /// The same tree as Drive would list it, for the walk that earns `isExact`.
        static func pages() -> [String: [DriveFileListPage]] {
            [
                root: [
                    DriveFileListPage(
                        files: [
                            driveFile("a.bin", parent: root, size: 4_000_000_000),
                            driveFile("b.bin", parent: root, size: 500_000_000),
                            driveFolder(sub, parent: root),
                            driveDoc("notes", parent: root),
                        ]
                    )
                ],
                sub: [
                    DriveFileListPage(
                        files: [driveFile("c.bin", parent: sub, size: 300_000_000)]
                    )
                ],
            ]
        }

        static func driveFile(_ id: String, parent: String, size: Int64) -> DriveFile {
            DriveFile(
                id: id,
                name: id,
                mimeType: DriveMimeType.binary,
                parents: [parent],
                size: size,
                md5Checksum: "d41d8cd98f00b204e9800998ecf8427e"
            )
        }

        static func driveFolder(_ id: String, parent: String) -> DriveFile {
            DriveFile(id: id, name: id, mimeType: DriveMimeType.folder, parents: [parent])
        }

        static func driveDoc(_ id: String, parent: String) -> DriveFile {
            DriveFile(
                id: id,
                name: id,
                mimeType: "application/vnd.google-apps.document",
                parents: [parent]
            )
        }
    }
}

/// Records every working-set signal, and — the half AC2 is actually about — lets a test observe
/// the store **at the moment the signal is made**.
///
/// R7 requires the membership row to be committed *before* the signal, because an item outside the
/// working set has no channel by which its changed content policy reaches the system. A test that
/// checked the row afterwards would pass against an implementation that signalled first.
final class RecordingSignaller: SyncSignalling, @unchecked Sendable {
    private let lock = NSLock()
    private var domains: [String] = []
    /// Called synchronously inside `signalWorkingSet`, before it returns.
    var atSignal: (@Sendable () -> Void)?
    /// A shared ordering log, so `clearPin`'s signal-then-stabilize order is assertable (AC14).
    var order: OrderingLog?

    var signalledDomains: [String] {
        lock.lock()
        defer { lock.unlock() }
        return domains
    }

    var signalCount: Int { signalledDomains.count }

    func signalWorkingSet(domainId: String) async throws {
        atSignal?()
        order?.record("signal")
        lock.lock()
        domains.append(domainId)
        lock.unlock()
    }
}

/// A shared, ordered list of events, for assertions about sequence rather than about occurrence.
final class OrderingLog: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var events: [String] = []

    func record(_ event: String) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }
}

/// R18's enforcement, and the reason AC7 is a real gate.
///
/// The double **fails the test** when asked for an identifier it has never enumerated, rather than
/// throwing an error the engine could catch and swallow. A swallowed error looks exactly like
/// progress from outside, which is how "we asked the system for something it had never heard of"
/// ships unnoticed.
final class RecordingRequester: PinDownloadRequesting, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var requests: [(identifier: String, kind: PinDownloadKind)] = []
    /// Identifiers the fake system knows. Empty means "knows everything", for tests that are not
    /// about R18.
    var known: Set<String> = []
    /// Identifiers to reject, so the failure branch is exercised.
    var rejecting: Set<String> = []
    var onUnknown: (@Sendable (String) -> Void)?

    var requestedIdentifiers: [String] {
        lock.lock()
        defer { lock.unlock() }
        return requests.map(\.identifier)
    }

    /// How many times each identifier was asked for. AC9's no-duplicate assertion counts these
    /// across two engine lifetimes.
    var requestCounts: [String: Int] {
        lock.lock()
        defer { lock.unlock() }
        return requests.reduce(into: [:]) { counts, request in
            counts[request.identifier, default: 0] += 1
        }
    }

    func requestDownload(itemIdentifier: String, kind: PinDownloadKind) async throws {
        if !known.isEmpty, !known.contains(itemIdentifier) {
            onUnknown?(itemIdentifier)
            throw NSError(
                domain: "PinTestDoubles",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "the system was asked for an identifier it has never enumerated: "
                        + itemIdentifier
                ]
            )
        }
        lock.lock()
        requests.append((itemIdentifier, kind))
        lock.unlock()
        if rejecting.contains(itemIdentifier) {
            throw NSError(domain: "PinTestDoubles", code: 2)
        }
    }
}

/// A settable free-space figure, so R21's reserve floor is a test input rather than a property of
/// the machine running the suite.
final class SettableFreeSpace: FreeSpaceReporting, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64

    init(_ value: Int64) { self.value = value }

    var bytes: Int64 {
        get {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        set {
            lock.lock()
            value = newValue
            lock.unlock()
        }
    }

    func freeBytes() throws -> Int64 { bytes }
}

/// A pre-flight answer the test chooses, so the engine's threshold branches can be driven without
/// building a 41.8 GB fixture.
struct FixedSizing: PinnableSizing {
    var result: PinnableSizeResult
    func pinnableSize(root: String) async throws -> PinnableSizeResult { result }
}

/// `waitForStabilization`, recorded into the same ordering log as the signal (AC14).
final class RecordingStabilizer: PinDomainStabilizing, @unchecked Sendable {
    let order: OrderingLog
    private let lock = NSLock()
    private(set) var callCount = 0

    init(order: OrderingLog) { self.order = order }

    func waitForStabilization() async throws {
        order.record("stabilize")
        lock.lock()
        callCount += 1
        lock.unlock()
    }
}

/// One observation of the system's materialized set, chosen by the test. This is the only thing
/// that may write `materialized` (R13), so it is the only place a test can put an item there.
struct FixedMaterializedSet: MaterializedSetObserving {
    var fileIds: Set<String>
    func observeMaterializedSet(scope: Set<String>) async throws -> MaterializedSetObservation {
        MaterializedSetObservation(fileIds: fileIds.intersection(scope))
    }
}
