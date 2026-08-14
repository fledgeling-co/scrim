import Foundation
import GRDB
import SyncStore

// Multi-process fixture. Modes are driven by the SPM tests (AC3, AC5/AC8 memory isolation) and
// by the entitled spike harness (R1/AC4). Every mode takes the store directory as argv[2] so the
// same binary works over a temp directory (SPM) and over an App Group container (entitled).
//
// Honest boundary: when this binary is launched by `swift test` it is UNSANDBOXED and not
// App-Group-entitled. Runs in that configuration exercise SQLite WAL across two OS processes on
// an ordinary filesystem — they do NOT exercise the sandbox-mediated directory-write mechanic the
// R1 spike exists to settle (`claude-local.md` §1.3). See docs/spikes/SCR-0001-wal-spike.md.

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

private func peakResidentBytes() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(
        MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
    )
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &count)
        }
    }
    return result == KERN_SUCCESS ? info.resident_size_max : 0
}

private func openExtensionStore(_ directory: String) throws -> ExtensionStore {
    try ExtensionStore.open(
        locator: DirectoryAppGroupLocator(directory: URL(fileURLWithPath: directory)),
        quiescenceInterval: 0.25
    )
}

private func openHostStore(_ directory: String) throws -> HostStore {
    try HostStore.open(
        locator: DirectoryAppGroupLocator(directory: URL(fileURLWithPath: directory)),
        quiescenceInterval: 0.25
    )
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    fail(
        """
        usage: SyncStoreSpikeHelper <mode> <store-directory> [options]
          claim-then-block <dir> <domain> <owner> <ready-file>
          write-load <dir> <domain> <owner> <seconds> <target-tps> [--read]
          host-command-load <dir> <domain> <seconds> <target-tps>
          integrity <dir>
          rss-baseline <dir>
          rss-read <dir> <domain>
          seed-items <dir> <domain> <count>
        """
    )
}

let mode = arguments[1]
let directory = arguments[2]

do {
    switch mode {
    // AC3: claim a transfer, write byte progress, commit, announce readiness, then block.
    // The test SIGKILLs this process at exactly that point.
    case "claim-then-block":
        guard arguments.count >= 6 else { fail("claim-then-block needs <domain> <owner> <ready-file>") }
        let domain = arguments[3]
        let owner = arguments[4]
        let readyFile = arguments[5]
        let store = try openExtensionStore(directory)
        guard let claimed = try store.claimNextTransfer(domainId: domain, owner: owner) else {
            fail("no pending transfer to claim")
        }
        guard let id = claimed.id else { fail("claimed transfer has no id") }
        try store.recordTransferProgress(
            id: id,
            owner: owner,
            bytesTransferred: 4_096,
            sessionUri: nil,
            sessionUriExpiresAt: nil
        )
        // Both writes are committed by the time this lands on disk. Everything after this point
        // is before any terminal-state write, which is the deterministic kill point AC3 names.
        try Data("\(id)".utf8).write(to: URL(fileURLWithPath: readyFile), options: .atomic)
        print("ready \(id)")
        fflush(stdout)
        while true { Thread.sleep(forTimeInterval: 3600) }

    // AC4 / R1: sustained write load from an extension-role process, optionally reading too.
    case "write-load":
        guard arguments.count >= 7 else {
            fail("write-load needs <domain> <owner> <seconds> <target-tps> [--read]")
        }
        let domain = arguments[3]
        let owner = arguments[4]
        let seconds = Double(arguments[5]) ?? 60
        let targetTPS = Double(arguments[6]) ?? 100
        let alsoRead = arguments.contains("--read")
        let store = try openExtensionStore(directory)
        let interval = 1.0 / max(targetTPS, 1)
        let deadline = Date().addingTimeInterval(seconds)
        var written = 0
        var busySurfaced = 0
        var maxOperationSeconds = 0.0
        var index = 0
        while Date() < deadline {
            let started = Date()
            do {
                try store.upsertItems([
                    Item(
                        fileId: "\(owner)-\(index)",
                        domainId: domain,
                        name: "item-\(index)",
                        mimeType: "application/octet-stream",
                        contentVersion: "v\(index)"
                    )
                ])
                written += 1
            } catch let error as StoreError {
                if case .busyRetryExhausted = error { busySurfaced += 1 } else { throw error }
            }
            if alsoRead {
                _ = try store.itemPage(domainId: domain, parentId: nil, after: nil, limit: 100)
            }
            let elapsed = Date().timeIntervalSince(started)
            maxOperationSeconds = max(maxOperationSeconds, elapsed)
            index += 1
            let remaining = interval - elapsed
            if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
        }
        store.close()
        print("written=\(written) busySurfaced=\(busySurfaced) maxOpSeconds=\(maxOperationSeconds)")

    // AC4 / R1: the host-role process. Writes only the command table, reads everything else.
    case "host-command-load":
        guard arguments.count >= 6 else {
            fail("host-command-load needs <domain> <seconds> <target-tps>")
        }
        let domain = arguments[3]
        let seconds = Double(arguments[4]) ?? 60
        let targetTPS = Double(arguments[5]) ?? 50
        let store = try openHostStore(directory)
        let interval = 1.0 / max(targetTPS, 1)
        let deadline = Date().addingTimeInterval(seconds)
        var written = 0
        var busySurfaced = 0
        var maxOperationSeconds = 0.0
        while Date() < deadline {
            let started = Date()
            do {
                try store.enqueue(
                    Command(domainId: domain, name: .retryTransfer, payload: "{\"n\":\(written)}")
                )
                written += 1
            } catch let error as StoreError {
                if case .busyRetryExhausted = error { busySurfaced += 1 } else { throw error }
            }
            _ = try store.itemCount(domainId: domain)
            let elapsed = Date().timeIntervalSince(started)
            maxOperationSeconds = max(maxOperationSeconds, elapsed)
            let remaining = interval - elapsed
            if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
        }
        store.close()
        print("written=\(written) busySurfaced=\(busySurfaced) maxOpSeconds=\(maxOperationSeconds)")

    case "integrity":
        let path = StoreLayout.databaseURL(
            in: URL(fileURLWithPath: directory)
        ).path
        let pool = try DatabasePool(path: path, configuration: StoreConfiguration.makeConfiguration(label: "integrity"))
        let result = try pool.read { db in
            try String.fetchOne(db, sql: "PRAGMA integrity_check") ?? "missing"
        }
        try pool.close()
        print(result)

    // AC8: peak RSS of a process that opens nothing, so the harness's own footprint can be
    // subtracted from the loaded run.
    case "rss-baseline":
        print("peakResidentBytes=\(peakResidentBytes())")

    case "rss-read":
        guard arguments.count >= 4 else { fail("rss-read needs <domain>") }
        let domain = arguments[3]
        let store = try openExtensionStore(directory)
        var cursor: String?
        var seen = 0
        for _ in 0..<10 {
            let page = try store.itemPage(
                domainId: domain,
                parentId: nil,
                after: cursor,
                limit: 1_000
            )
            seen += page.count
            cursor = page.last?.fileId
            if page.isEmpty { break }
        }
        store.close()
        print("rows=\(seen) peakResidentBytes=\(peakResidentBytes())")

    case "seed-items":
        guard arguments.count >= 5 else { fail("seed-items needs <domain> <count>") }
        let domain = arguments[3]
        let count = Int(arguments[4]) ?? 0
        let store = try openExtensionStore(directory)
        var batch: [Item] = []
        batch.reserveCapacity(1_000)
        for index in 0..<count {
            batch.append(
                Item(
                    fileId: String(format: "file-%08d", index),
                    domainId: domain,
                    parentId: "root",
                    name: "item-\(index).bin",
                    mimeType: "application/octet-stream",
                    remoteSize: Int64(index),
                    contentVersion: "v\(index)",
                    isMaterialized: index % 4 == 0,
                    localBytes: index % 4 == 0 ? Int64(index) : 0
                )
            )
            if batch.count == 1_000 {
                try store.upsertItems(batch)
                batch.removeAll(keepingCapacity: true)
            }
        }
        if !batch.isEmpty { try store.upsertItems(batch) }
        try store.store.checkpointNow()
        store.close()
        print("seeded=\(count)")

    default:
        fail("unknown mode \(mode)")
    }
} catch {
    fail("helper failed in mode \(mode): \(error)")
}
