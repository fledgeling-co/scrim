import Foundation

/// R1/R3 — the file the user attaches to an email.
///
/// The manifest lists every other file with its byte size, which is what makes "the bundle
/// contains what it says it contains" checkable by the person sending it rather than only by us.
/// It does not list itself: its own size is not known until it has been written, and a
/// self-referential entry that is wrong is worse than one that is absent.
public struct DiagnosticsManifest: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var fileName: String
        public var byteSize: Int
    }

    public var schemaVersion: Int
    public var collectedAt: Date
    public var files: [Entry]
    /// A1 — set when log inclusion was truncated to fit the size cap, with how many entries went.
    public var truncated: Bool
    public var truncatedEntries: Int
}

/// R1 — where the user chose to put the file, asked for by suggested name.
///
/// A closure rather than an `NSSavePanel` call, because a panel cannot run under `swift test` and
/// because the panel is the one part of R1 that genuinely needs a signed build. Everything either
/// side of it — what goes in, and that nothing survives outside the chosen path — is testable
/// through this seam.
public typealias DiagnosticsSaveDestination = @Sendable (String) async -> URL?

public enum DiagnosticsBundleError: Error, Equatable {
    /// The user dismissed the save panel. Not a failure, and never surfaced as an alert.
    case cancelled
    case couldNotCompress(String)
}

/// R1–R8 — assembles the bundle, compresses it, hands it to the chosen destination, and leaves
/// nothing behind.
///
/// **Nothing here reaches the network** (R2). There is no `URLSession`, no `NWConnection` and no
/// upload path in this file or in any other file of this feature, and a source scan asserts it
/// with a positive control so that the scan finding nothing means the files were read.
public struct DiagnosticsBundle: Sendable {
    /// A1 — the cap. Log inclusion is truncated oldest-first to fit, and the truncation is
    /// recorded in the manifest.
    public static let maximumBytes = 25 * 1024 * 1024

    public static let reportFileName = "report.json"
    public static let manifestFileName = "manifest.json"
    public static let systemLogsUnavailableFileName = "system-logs-unavailable.txt"

    /// `FileManager.default` rather than an injected one: every operation used here is
    /// documented thread-safe on the shared instance, and an injectable `FileManager` is not
    /// `Sendable`, so holding one would make this type unusable from the async call site it
    /// exists for.
    private var fileManager: FileManager { .default }

    /// Where the staging directory and the intermediate archive are created. Injectable so a test
    /// can hand over an empty directory and assert it is empty again afterwards — R2's "no copy is
    /// retained" is otherwise a claim about the whole system temporary directory, which on a
    /// working machine holds tens of thousands of unrelated entries and takes the better part of a
    /// minute to enumerate twice.
    private let stagingRoot: URL

    public init(stagingRoot: URL = FileManager.default.temporaryDirectory) {
        self.stagingRoot = stagingRoot
    }

    /// R1 — `Scrim-diagnostics-<yyyyMMdd-HHmmss>.zip`, in the user's own time zone because it is
    /// the timestamp they will describe on the phone.
    public static func fileName(at date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "Scrim-diagnostics-\(formatter.string(from: date)).zip"
    }

    /// A1 — drops the oldest entries until the serialised report fits, and reports how many went.
    ///
    /// Measuring the serialised size rather than estimating it costs an encode per attempt and
    /// is worth it: the alternative is a guess that is wrong in the direction of producing a
    /// bundle the user's mail client refuses.
    static func fitting(
        input: DiagnosticsInput,
        redaction: Redaction,
        limit: Int
    ) throws -> (report: DiagnosticsReport, data: Data, truncated: Int) {
        var working = input
        var dropped = 0

        while true {
            let report = DiagnosticsReport.build(from: working, redaction: redaction)
            let data = try report.serialized()
            if data.count <= limit || working.logEntries.isEmpty {
                return (report, data, dropped)
            }
            // Oldest-first: sort once, then remove a proportional slice so a very large log set
            // does not cost one encode per entry.
            working.logEntries.sort { $0.timestamp < $1.timestamp }
            let remove = max(1, working.logEntries.count / 4)
            working.logEntries.removeFirst(remove)
            dropped += remove
        }
    }

    /// Writes the bundle and returns where it ended up.
    ///
    /// R2's second half — "no copy is retained after the save panel completes" — is the `defer`:
    /// the staging directory and the intermediate archive are removed on every exit from this
    /// function, including the throwing ones and the cancelled one.
    @discardableResult
    public func write(
        input: DiagnosticsInput,
        redaction: Redaction = Redaction(),
        systemLogsUnavailable: String? = nil,
        to destination: DiagnosticsSaveDestination
    ) async throws -> URL {
        let staging = stagingRoot
            .appendingPathComponent("scrim-diagnostics-\(UUID().uuidString)", isDirectory: true)
        let payload = staging.appendingPathComponent("Scrim-diagnostics", isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }

        try fileManager.createDirectory(at: payload, withIntermediateDirectories: true)

        let fitted = try Self.fitting(
            input: input,
            redaction: redaction,
            limit: Self.maximumBytes
        )
        try fitted.data.write(to: payload.appendingPathComponent(Self.reportFileName))

        if let systemLogsUnavailable {
            try Data(systemLogsUnavailable.utf8)
                .write(to: payload.appendingPathComponent(Self.systemLogsUnavailableFileName))
        }

        try writeManifest(
            in: payload,
            collectedAt: input.collectedAt,
            truncatedEntries: fitted.truncated
        )

        let archive = try compress(payload, into: staging)

        guard let chosen = await destination(Self.fileName(at: input.collectedAt)) else {
            throw DiagnosticsBundleError.cancelled
        }
        if fileManager.fileExists(atPath: chosen.path) {
            try fileManager.removeItem(at: chosen)
        }
        try fileManager.moveItem(at: archive, to: chosen)
        return chosen
    }

    private func writeManifest(in payload: URL, collectedAt: Date, truncatedEntries: Int) throws {
        let names = try fileManager.contentsOfDirectory(atPath: payload.path).sorted()
        let entries = try names.map { name -> DiagnosticsManifest.Entry in
            let attributes = try fileManager.attributesOfItem(
                atPath: payload.appendingPathComponent(name).path
            )
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            return DiagnosticsManifest.Entry(fileName: name, byteSize: size)
        }

        let manifest = DiagnosticsManifest(
            schemaVersion: DiagnosticsReport.currentSchemaVersion,
            collectedAt: collectedAt,
            files: entries,
            truncated: truncatedEntries > 0,
            truncatedEntries: truncatedEntries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest)
            .write(to: payload.appendingPathComponent(Self.manifestFileName))
    }

    /// `NSFileCoordinator`'s `.forUploading` read produces a zip of a directory, which is how the
    /// system itself zips things and is why this feature ships no compression code of its own.
    /// The coordinated read hands back a temporary archive that is valid only inside the block,
    /// so it is copied out before returning.
    private func compress(_ directory: URL, into staging: URL) throws -> URL {
        let destination = staging.appendingPathComponent("archive.zip")
        var coordinationError: NSError?
        var copyError: Error?

        NSFileCoordinator().coordinate(
            readingItemAt: directory,
            options: [.forUploading],
            error: &coordinationError
        ) { archive in
            do {
                try fileManager.copyItem(at: archive, to: destination)
            } catch {
                copyError = error
            }
        }

        if let coordinationError {
            throw DiagnosticsBundleError.couldNotCompress(String(describing: coordinationError))
        }
        if let copyError {
            throw DiagnosticsBundleError.couldNotCompress(String(describing: copyError))
        }
        return destination
    }
}
