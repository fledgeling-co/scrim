// SCR-0015 — a second OS process for the transfer-log durability test.
//
// Writes N records through `SpikeAppendOnlyLog` and then **kills itself with `SIGKILL`**, so the
// process never runs a `deinit`, never closes the descriptor and never gets an atexit flush. The
// parent then re-reads the file and asserts every record is present.
//
// This exists because the alternative — writing and reading in-process — cannot distinguish a log
// that `fsync`s per record from one that flushes on close, and R12's duplicate count is computed
// entirely from this file. A log that buffers makes AC7's answer always zero, which is the failure
// mode that looks like a perfect result.
//
// Same shape as `ScrimLockProbe` and `SyncStoreSpikeHelper`: a probe target the SPM tests drive.
// It is not in `project.yml`, so no Xcode target builds it and nothing ships it.
//
// Usage: ScrimPinLogProbe <log-path> <record-count>

import Foundation
import PinSpike

#if SCRIM_PIN_SPIKE

    let arguments = CommandLine.arguments
    guard arguments.count == 3, let count = Int(arguments[2]) else {
        FileHandle.standardError.write(Data("usage: ScrimPinLogProbe <log-path> <count>\n".utf8))
        exit(2)
    }

    do {
        let log = try SpikeAppendOnlyLog(url: URL(fileURLWithPath: arguments[1]))
        let base = Date(timeIntervalSince1970: 2_000)
        for index in 0..<count {
            try log.append(
                SpikeTransferEvent(
                    at: base.addingTimeInterval(Double(index)),
                    fileID: "blob-\(index)",
                    contentVersion: "v1",
                    bytes: 4_096,
                    reachedTerminal: true
                )
            )
        }
        // Inside the `do`, and inside `withExtendedLifetime`, on purpose. Killing after the scope
        // ends would let `log` deinit first — a clean close — and the test would then pass against
        // an implementation that flushes on close, which is exactly what it exists to reject.
        // (Measured: it did, until this was fixed.)
        _ = withExtendedLifetime(log) {
            kill(getpid(), SIGKILL)
        }
    } catch {
        FileHandle.standardError.write(Data("probe failed: \(error)\n".utf8))
        exit(1)
    }

    // Unreachable; present so the compiler sees a terminating path.
    _exit(0)

#else

    FileHandle.standardError.write(Data("ScrimPinLogProbe built without SCRIM_PIN_SPIKE\n".utf8))
    exit(2)

#endif
