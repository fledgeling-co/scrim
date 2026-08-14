import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Scaffolding for the SCR-0016 suite.
///
/// The doubles are **recorders**, not stubs, because most of what this feature has to be right
/// about is which call it made and in what order: that `clearPin` completed before the first
/// `evictItem` (clause 11), that an overlapping request produced one traversal rather than two
/// (AC6), and that a ceiling pass at its default issued no eviction at all (AC8). A stub that
/// answered correctly would hide every one of those.
///
/// `RecordingEvictor` carries a **mutable materialized set** it edits as it evicts, so a fake can
/// evict some siblings and then fail — which is the partial outcome the whole feature is arranged
/// around, and a fake that only succeeded or only failed could not produce it.
enum EvictionFixtures {
    static let domainId = "domain-scr0016"
    static let domainIdentifier = "11111111-2222-3333-4444-555555555555"
    static let accountId = "account-scr0016"

    static func makeStore() throws -> (store: ExtensionStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0016Tests", isDirectory: true)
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
            name: fileId,
            mimeType: DriveMimeType.folder,
            contentVersion: "cv-\(fileId)",
            metadataVersion: "mv-\(fileId)"
        )
    }

    static func blob(
        _ fileId: String,
        parentId: String? = "root",
        bytes: Int64 = 1_000,
        materialized: Bool = true
    ) -> Item {
        Item(
            fileId: fileId,
            domainId: domainId,
            parentId: parentId,
            name: "\(fileId).bin",
            mimeType: DriveMimeType.binary,
            remoteSize: bytes,
            contentVersion: "cv-\(fileId)",
            metadataVersion: "mv-\(fileId)",
            isMaterialized: materialized,
            localBytes: materialized ? bytes : 0
        )
    }

    static func identifier(_ fileId: String) -> String {
        DriveItemIdentifier(
            domainIdentifier: domainIdentifier,
            driveId: nil,
            fileId: fileId
        )!.rawValue
    }

    static func fileId(from identifier: String) -> String {
        DriveItemIdentifier(rawValue: identifier)?.fileId ?? identifier
    }

    // MARK: - Errors, in the exact shapes `NSFileProviderError.h` documents

    static func nonEvictableChildren(_ children: [NSError]) -> NSError {
        NSError(
            domain: EvictionErrorMapper.fileProviderDomain,
            code: EvictionErrorMapper.Code.nonEvictableChildren,
            userInfo: [NSMultipleUnderlyingErrorsKey: children]
        )
    }

    /// An underlying error as the header describes one: `NSURLErrorKey` set to the offending
    /// item's URL, and a domain/code from the four the header lists.
    static func offender(url: URL, domain: String, code: Int) -> NSError {
        NSError(domain: domain, code: code, userInfo: [NSURLErrorKey: url])
    }

    static func url(_ name: String) -> URL {
        URL(fileURLWithPath: "/Users/tester/Library/CloudStorage/Scrim/\(name)")
    }
}

/// A mutable set the evictor edits and the observer reads, so the two doubles model one system
/// rather than two independent fictions that can disagree.
final class MaterializedSetBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Set<String>

    init(_ value: Set<String>) { self.value = value }

    var current: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func remove(_ fileIds: Set<String>) {
        lock.lock()
        value.subtract(fileIds)
        lock.unlock()
    }
}

/// An ordered log shared by every double, so clause 11's "the pin was cleared **before** the first
/// eviction" is an assertion about one sequence rather than about two counters.
final class EvictionCallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func append(_ entry: String) {
        lock.lock()
        entries.append(entry)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    var evictions: [String] {
        all.filter { $0.hasPrefix("evict:") }.map { String($0.dropFirst("evict:".count)) }
    }

    var pinClears: [String] {
        all.filter { $0.hasPrefix("clearPin:") }.map { String($0.dropFirst("clearPin:".count)) }
    }
}

/// `ItemEvicting` with a call log, per-identifier injectable failures, and a materialized set it
/// mutates as it succeeds.
final class RecordingEvictor: ItemEvicting, @unchecked Sendable {
    private let lock = NSLock()
    private let log: EvictionCallLog
    private let box: MaterializedSetBox
    /// Which `fileId`s each identifier's subtree covers, so a successful directory eviction
    /// removes its descendants the way the real recursive call does.
    private let subtrees: [String: Set<String>]
    /// What a *failing* call still managed to remove before it hit the blocker.
    ///
    /// `NSFileProviderManager.evictItem` documents exactly this: "If the system encounters a
    /// nonevictable child, eviction stops immediately… The system may have evicted other
    /// materialized items, based on the traversal order." A fake that only ever succeeded
    /// wholesale or failed wholesale could not produce the partial outcome this feature exists
    /// to report.
    private let partialEvictions: [String: Set<String>]
    private var failures: [String: NSError]
    /// Called before each eviction, so a fixture can change what fails on the next pass — which
    /// is AC3's "blocks on one new item per pass".
    var beforeEviction: (@Sendable (String, RecordingEvictor) -> Void)?

    init(
        log: EvictionCallLog,
        box: MaterializedSetBox,
        subtrees: [String: Set<String>] = [:],
        partialEvictions: [String: Set<String>] = [:],
        failures: [String: NSError] = [:]
    ) {
        self.log = log
        self.box = box
        self.subtrees = subtrees
        self.partialEvictions = partialEvictions
        self.failures = failures
    }

    func setFailure(_ error: NSError?, for fileId: String) {
        lock.lock()
        failures[fileId] = error
        lock.unlock()
    }

    func evictItem(itemIdentifier: String) async throws {
        let fileId = EvictionFixtures.fileId(from: itemIdentifier)
        log.append("evict:\(fileId)")
        beforeEviction?(fileId, self)
        lock.lock()
        let failure = failures[fileId]
        lock.unlock()
        if let failure {
            // The real call may already have evicted siblings before it hit the blocker.
            box.remove(partialEvictions[fileId] ?? [])
            throw failure
        }
        box.remove(subtrees[fileId] ?? [fileId])
    }
}

/// The system's own materialized set, read from the same box the evictor mutates.
struct BoxedMaterializedSet: MaterializedSetObserving {
    let box: MaterializedSetBox
    let log: EvictionCallLog?

    func observeMaterializedSet(scope: Set<String>) async throws -> MaterializedSetObservation {
        log?.append("observe")
        return MaterializedSetObservation(fileIds: box.current.intersection(scope))
    }
}

/// SCR-0019's `clearPin(root:)`, recorded into the shared ordered log.
struct RecordingPinClearer: PinClearing {
    let log: EvictionCallLog

    func clearPin(root: String) async throws {
        log.append("clearPin:\(root)")
    }
}

/// A resolver with a fixed URL → `fileId` table, standing in for
/// `getIdentifierForUserVisibleFileAtURL:`. A URL absent from the table is R6's case.
struct TableUserVisibleFiles: UserVisibleFileResolving {
    let table: [URL: String]

    func fileId(forUserVisibleFileAt url: URL) async -> String? { table[url] }
}
