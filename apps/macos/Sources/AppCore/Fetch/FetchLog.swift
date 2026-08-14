#if canImport(FileProvider)
    import Foundation

    /// Clause 17 — the only thing this path can say out loud.
    ///
    /// **The rule is structural, not a prohibition on strings.** "No token ever appears in any log
    /// line" is not assertable; "this record type has exactly three fields, and none of them can
    /// hold a token or a byte of file content" is. A call site that wanted to log a URL, a header
    /// or a body would have nowhere to put it.
    public struct FetchLogRecord: Sendable, Equatable {
        public let fileId: String
        public let byteCount: Int64
        /// Nil on success. Otherwise the clause-9 classification, and only that — never the
        /// error's message, which can carry a server-supplied string.
        public let classification: FetchErrorKind?

        public init(fileId: String, byteCount: Int64, classification: FetchErrorKind?) {
            self.fileId = fileId
            self.byteCount = byteCount
            self.classification = classification
        }

        /// The rendered line. Composed here so no call site composes one of its own.
        public var line: String {
            "fetch fileId=\(fileId) bytes=\(byteCount) "
                + "outcome=\(classification?.rawValue ?? "succeeded")"
        }
    }

    /// Redaction still happens on the way out, for the same reason SCR-0002's `AuthLog` does it
    /// there: a `fileId` is not credential material, but the vault is the boundary and a boundary
    /// with an exception is not one.
    public struct FetchLog: Sendable {
        private let sink: LogSink
        private let vault: SecretVault

        public init(sink: LogSink, vault: SecretVault = .shared) {
            self.sink = sink
            self.vault = vault
        }

        public func record(_ record: FetchLogRecord) {
            sink.write("[fetch] \(vault.redact(record.line))")
        }
    }
#endif
