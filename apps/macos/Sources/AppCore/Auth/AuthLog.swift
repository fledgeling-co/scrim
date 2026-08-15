import Foundation
import os

/// The single place a Scrim auth message is allowed to reach a log.
///
/// Spec R30: redaction happens here, not at each call site. Every message is scrubbed
/// against `SecretVault` before it reaches a sink, so a token that a call site interpolated
/// by mistake is still removed.
public protocol LogSink: Sendable {
    func write(_ message: String)
}

public struct AuthLog: Sendable {
    private let sink: LogSink
    private let vault: SecretVault
    private let subsystem: String

    public init(sink: LogSink, vault: SecretVault = .shared, subsystem: String = "auth") {
        self.sink = sink
        self.vault = vault
        self.subsystem = subsystem
    }

    public func info(_ message: @autoclosure () -> String) {
        emit("info", message())
    }

    public func notice(_ message: @autoclosure () -> String) {
        emit("notice", message())
    }

    public func error(_ message: @autoclosure () -> String, error: Error? = nil) {
        if let error {
            emit("error", "\(message()) — \(String(describing: error))")
        } else {
            emit("error", message())
        }
    }

    private func emit(_ level: String, _ message: String) {
        sink.write("[\(subsystem)] \(level): \(vault.redact(message))")
    }
}

/// Production sink. `os_log` treats interpolations as public only when told to; everything
/// written here has already passed the redaction boundary.
public struct OSLogSink: LogSink {
    private let logger: Logger

    public init(subsystem: String = "scrim.fledgeling.app", category: String = "auth") {
        self.logger = Logger(subsystem: subsystem, category: category)
    }

    public func write(_ message: String) {
        logger.log("\(message, privacy: .public)")
    }
}

/// Captures everything written, for the A13 full-sequence secrecy test.
public final class CapturingLogSink: LogSink, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    public init() {}

    public func write(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        lines.append(message)
    }

    public var captured: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    public var joined: String { captured.joined(separator: "\n") }
}
