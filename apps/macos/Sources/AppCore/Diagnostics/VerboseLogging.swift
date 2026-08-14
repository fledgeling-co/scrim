import Foundation

/// The two durable facts this feature keeps outside SQLite, and the one way they are written.
///
/// **Why not the shared store's database.** R13 and R16(b) both say "the shared store", and the
/// shared store is the App Group container — but SCR-0001 owns its *schema*, and neither of these
/// values is sync state. Adding a settings table would be a migration into another feature's
/// schema, with its audit and migration tests, to hold two scalars that no query ever joins
/// against. They live as small files in the same App Group directory, which is the property that
/// actually matters: both processes read one value.
///
/// **Why the write is not `Data.write(to:)`.** R16(b) requires the rebuild marker to be flushed
/// *before* any call that can relocate data, and the whole point of that marker is to survive the
/// crash that happens a moment later. An atomic rename makes the file appear whole; it does not
/// make it appear at all if the machine loses power first. `synchronize()` is what closes that,
/// and it is cheap on a file this size.
public struct DurableJSONFile<Value: Codable & Sendable>: Sendable {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `nil` when the file is absent or unreadable. An unreadable marker is treated as no marker
    /// rather than as an error: the caller's alternative is to refuse to launch.
    public func load() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Value.self, from: data)
    }

    /// Writes and flushes to the storage device before returning.
    public func save(_ value: Value) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: [.atomic])

        // The rename made it whole; this makes it present.
        if let handle = try? FileHandle(forWritingTo: url) {
            try? handle.synchronize()
            try? handle.close()
        }
    }

    public func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// R13–R15 — the auto-expiring verbose-logging window.
///
/// The expiry is **stored, not held in a timer** (R14). A timer dies with the process that armed
/// it, and the two processes that must agree about this value are not the same process; a stored
/// instant is read identically by both, and by both again after a restart. Nothing has to survive
/// a relaunch except a date.
public struct VerboseLoggingWindow: Codable, Equatable, Sendable {
    /// `nil` means the toggle has never been on, or was turned off explicitly.
    public var expiresAt: Date?

    public static let off = VerboseLoggingWindow(expiresAt: nil)

    public init(expiresAt: Date?) {
        self.expiresAt = expiresAt
    }

    /// R14 — expiry is checked on every read, so an expired window reads as off everywhere
    /// without anything having run at the moment it lapsed.
    public func isActive(at now: Date) -> Bool {
        guard let expiresAt else { return false }
        return now < expiresAt
    }

    /// R15 — what the UI shows while the toggle is on. `nil` once it has lapsed.
    public func remaining(at now: Date) -> TimeInterval? {
        guard let expiresAt, now < expiresAt else { return nil }
        return expiresAt.timeIntervalSince(now)
    }
}

/// The seam both processes read the window through.
public protocol VerboseLoggingStoring: Sendable {
    func loadVerboseLoggingWindow() -> VerboseLoggingWindow
    func saveVerboseLoggingWindow(_ window: VerboseLoggingWindow) throws
}

/// The App Group implementation: one file, in the directory SCR-0001's store already lives in.
public struct SharedVerboseLoggingStore: VerboseLoggingStoring {
    public static let fileName = "verbose-logging.json"

    private let file: DurableJSONFile<VerboseLoggingWindow>

    public init(directory: URL) {
        file = DurableJSONFile(url: directory.appendingPathComponent(Self.fileName))
    }

    public func loadVerboseLoggingWindow() -> VerboseLoggingWindow {
        file.load() ?? .off
    }

    public func saveVerboseLoggingWindow(_ window: VerboseLoggingWindow) throws {
        try file.save(window)
    }
}

/// R13–R15 — the toggle, as behaviour rather than as a stored boolean.
///
/// A caller never asks "is the flag set"; it asks `isEnabled(at:)`, which is the flag *and* the
/// expiry. There is no way to read one without the other, which is what makes "both processes
/// treat verbose logging as off once expiry has passed" true by construction rather than by every
/// call site remembering to check.
public struct VerboseLogging: Sendable {
    /// A2 — a reproduction session is a single sitting, and the brief flags the sync cost as
    /// measurable. Twenty-four hours is long enough to catch an overnight symptom and short
    /// enough that leaving it on is self-correcting.
    public static let duration: TimeInterval = 24 * 60 * 60

    private let store: VerboseLoggingStoring

    public init(store: VerboseLoggingStoring) {
        self.store = store
    }

    /// R14 — expiry is `now + 24 h`, written before the caller can observe the toggle as on.
    @discardableResult
    public func enable(at now: Date) throws -> VerboseLoggingWindow {
        let window = VerboseLoggingWindow(expiresAt: now.addingTimeInterval(Self.duration))
        try store.saveVerboseLoggingWindow(window)
        return window
    }

    public func disable() throws {
        try store.saveVerboseLoggingWindow(.off)
    }

    /// The read both processes make. Expired windows are reported as off; the stored value is
    /// left alone, because rewriting it would make an idle process the one that decides what a
    /// running one sees.
    public func window(at now: Date) -> VerboseLoggingWindow {
        let stored = store.loadVerboseLoggingWindow()
        return stored.isActive(at: now) ? stored : .off
    }

    public func isEnabled(at now: Date) -> Bool {
        window(at: now).isActive(at: now)
    }
}
