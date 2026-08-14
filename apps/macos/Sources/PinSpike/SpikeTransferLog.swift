#if SCRIM_PIN_SPIKE

    import Darwin
    import Foundation

    /// A JSON-lines file that is written with `O_APPEND` and `fsync`ed per record.
    ///
    /// **The only record in this harness that survives `SIGKILL`.** Everything else is either in
    /// the extension's memory or behind a SQLite transaction that a `SIGKILL` can leave uncommitted.
    /// If this buffers, R12's duplicate-transfer answer is always zero and AC7 passes on a harness
    /// that cannot see a duplicate — which is why the durability is asserted by tearing a process
    /// down without a clean close and re-reading the file, not by inspecting the code.
    public final class SpikeAppendOnlyLog: @unchecked Sendable {
        public let url: URL
        private let lock = NSLock()
        private var descriptor: Int32 = -1

        public init(url: URL) throws {
            self.url = url
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            // O_APPEND makes every write atomic with respect to other appenders, which matters
            // because the sampler and the transfer log can be driven from different queues.
            let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
            guard fd >= 0 else {
                throw SpikeLogError.cannotOpen(url.path, errno)
            }
            descriptor = fd
        }

        deinit {
            if descriptor >= 0 { close(descriptor) }
        }

        public func append<Record: Encodable>(_ record: Record) throws {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            // Sorted keys so a committed log diffs meaningfully between runs.
            encoder.outputFormatting = [.sortedKeys]
            var line = try encoder.encode(record)
            line.append(0x0A)

            lock.lock()
            defer { lock.unlock() }
            try line.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let written = write(
                        descriptor,
                        buffer.baseAddress!.advanced(by: offset),
                        buffer.count - offset
                    )
                    guard written > 0 else { throw SpikeLogError.writeFailed(errno) }
                    offset += written
                }
            }
            // Per record, not per batch. A batched flush is exactly the buffering this type exists
            // to refuse: the process it is recording can be killed between any two records.
            guard fsync(descriptor) == 0 else { throw SpikeLogError.syncFailed(errno) }
        }

        /// Re-reads the whole log. Malformed trailing bytes — a record torn by a kill mid-write —
        /// are dropped rather than failing the read, and counted so the drop is visible.
        public static func read<Record: Decodable>(
            _ type: Record.Type,
            from url: URL
        ) throws -> (records: [Record], malformedLines: Int) {
            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
                return ([], 0)
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var records: [Record] = []
            var malformed = 0
            for line in data.split(separator: 0x0A) {
                guard !line.isEmpty else { continue }
                if let record = try? decoder.decode(Record.self, from: Data(line)) {
                    records.append(record)
                } else {
                    malformed += 1
                }
            }
            return (records, malformed)
        }
    }

    public enum SpikeLogError: Error, Equatable {
        case cannotOpen(String, Int32)
        case writeFailed(Int32)
        case syncFailed(Int32)
    }

    /// One byte transfer, as it happened.
    public struct SpikeTransferEvent: Codable, Sendable, Equatable {
        public var at: Date
        public var fileID: String
        /// Drive's content version. Half the duplicate key: re-fetching a *changed* file is
        /// correct work, and counting it as a duplicate would make every arm look worse the more
        /// correctly it handled a remote update.
        public var contentVersion: String
        public var bytes: Int64
        /// True when the arm considered the item done after this transfer.
        public var reachedTerminal: Bool
        /// Marks the record written immediately after a relaunch, so the reader can say which side
        /// of the kill a transfer fell on without trusting wall-clock ordering alone.
        public var afterRestart: Bool

        public init(
            at: Date,
            fileID: String,
            contentVersion: String,
            bytes: Int64,
            reachedTerminal: Bool,
            afterRestart: Bool = false
        ) {
            self.at = at
            self.fileID = fileID
            self.contentVersion = contentVersion
            self.bytes = bytes
            self.reachedTerminal = reachedTerminal
            self.afterRestart = afterRestart
        }

        /// R12's key.
        public var duplicateKey: String { "\(fileID)@\(contentVersion)" }
    }

    /// AC7 — the duplicate-transfer count, itemized.
    public struct SpikeDuplicateReport: Codable, Sendable, Equatable {
        public struct Duplicate: Codable, Sendable, Equatable {
            public var fileID: String
            public var contentVersion: String
            public var bytesRetransferred: Int64
            public var occurrences: Int
        }

        public var duplicates: [Duplicate]
        public var totalDuplicateBytes: Int64 { duplicates.reduce(0) { $0 + $1.bytesRetransferred } }
        public var count: Int { duplicates.count }

        /// AC8 — anything terminal before the kill that is not terminal after it.
        public var regressedItems: [String]
    }

    /// Reads a transfer log and answers R12 and AC8 from it.
    ///
    /// Deliberately a pure function over the log rather than a query against the store: the store
    /// is written by the code under test and a `SIGKILL` can leave it saying whatever was last
    /// committed, which is the state a duplicate-counting query would have to trust.
    public enum SpikeTransferLog {
        public static func report(
            events: [SpikeTransferEvent],
            terminalAfterRun: Set<String>
        ) -> SpikeDuplicateReport {
            var terminalBefore: Set<String> = []
            var duplicates: [String: SpikeDuplicateReport.Duplicate] = [:]

            for event in events {
                if terminalBefore.contains(event.duplicateKey) {
                    var entry =
                        duplicates[event.duplicateKey]
                        ?? SpikeDuplicateReport.Duplicate(
                            fileID: event.fileID,
                            contentVersion: event.contentVersion,
                            bytesRetransferred: 0,
                            occurrences: 0
                        )
                    entry.bytesRetransferred += event.bytes
                    entry.occurrences += 1
                    duplicates[event.duplicateKey] = entry
                }
                if event.reachedTerminal { terminalBefore.insert(event.duplicateKey) }
            }

            // AC8 — an item terminal at any point in the log that the run does not end holding as
            // terminal has regressed. Keyed on fileID, because a content-version change is a new
            // item's worth of work rather than a regression.
            let everTerminal = Set(
                events.filter(\.reachedTerminal).map(\.fileID)
            )
            let regressed = everTerminal.subtracting(terminalAfterRun).sorted()

            return SpikeDuplicateReport(
                duplicates: duplicates.values.sorted { $0.fileID < $1.fileID },
                regressedItems: regressed
            )
        }
    }

#endif
