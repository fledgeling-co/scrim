import Foundation
import GRDB

/// R16 as a checkable invariant: no table, column or index in the schema may hold OAuth material.
///
/// Credentials live only in the Keychain (`openai-gpt56.md` §1.2 ownership table). This is a
/// naming check, not a proof — the byte-scan half of AC6 is what establishes that a value driven
/// through the write APIs lands only where it was written.
public enum SchemaAudit {
    /// The stated denylist from AC6(b). Kept absolute: the Drive `startPageToken` column is
    /// named `anchor_cursor` rather than `page_token` so no exemption is needed.
    public static let credentialVocabulary = [
        "token",
        "secret",
        "refresh",
        "credential",
        "password",
        "client_id",
        "code_verifier",
    ]

    public struct Finding: Equatable, CustomStringConvertible {
        public let kind: String
        public let name: String
        public let matchedTerm: String

        public var description: String { "\(kind) '\(name)' matches denied term '\(matchedTerm)'" }
    }

    /// Every schema name that matches the credential vocabulary. Empty means the schema declares
    /// nothing that reads as credential storage.
    public static func credentialNameFindings(_ db: Database) throws -> [Finding] {
        var findings: [Finding] = []

        func check(_ kind: String, _ name: String) {
            let lowered = name.lowercased()
            for term in credentialVocabulary where lowered.contains(term) {
                findings.append(Finding(kind: kind, name: name, matchedTerm: term))
            }
        }

        let tables = try String.fetchAll(
            db,
            sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
                ORDER BY name
                """
        )
        for table in tables {
            check("table", table)
            for column in try db.columns(in: table) {
                check("column", column.name)
            }
        }

        let indexes = try String.fetchAll(
            db,
            sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'index' AND name NOT LIKE 'sqlite_%'
                ORDER BY name
                """
        )
        for index in indexes {
            check("index", index)
        }

        return findings
    }

    /// Table names in the head schema, excluding SQLite's and GRDB's own bookkeeping.
    public static func applicationTables(_ db: Database) throws -> [String] {
        try String.fetchAll(
            db,
            sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'table'
                  AND name NOT LIKE 'sqlite_%'
                  AND name <> 'grdb_migrations'
                ORDER BY name
                """
        )
    }
}
