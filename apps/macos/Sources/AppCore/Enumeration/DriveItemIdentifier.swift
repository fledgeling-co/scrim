import Foundation

/// Byte-wise ordering, used wherever a spec says "byte-wise".
///
/// Swift's `String` comparison orders by Unicode canonical equivalence, not by raw bytes, so
/// `<` and a UTF-8 byte comparison can disagree on non-ASCII input. Clause 6 (case
/// disambiguation) and clause 7 (canonical parent) both pin *byte-wise* ordering because the
/// result is user-visible and has to be identical on every machine — so the comparison is
/// spelled out rather than delegated to `<`.
public enum ByteWiseOrder {
    public static func lessThan(_ lhs: String, _ rhs: String) -> Bool {
        var left = lhs.utf8.makeIterator()
        var right = rhs.utf8.makeIterator()
        while true {
            switch (left.next(), right.next()) {
            case let (l?, r?):
                if l != r { return l < r }
            case (nil, .some): return true
            case (.some, nil): return false
            case (nil, nil): return false
            }
        }
    }

    public static func sorted(_ values: [String]) -> [String] {
        values.sorted(by: lessThan)
    }
}

/// Clause 3 — `gdrive:<domainUUID>:<driveId-or-myDrive>:<googleFileId>`, stable for the life of
/// the file.
///
/// Rename, move, trash and untrash change item metadata and never this (clause 4), which is what
/// makes the identifier safe to hand the system: a File Provider item identifier is the only
/// handle macOS keeps, and one derived from a name or a path would break on the first rename.
///
/// The components are refused if they contain `:` or `/`. `:` is the separator, so a component
/// carrying one would not round-trip through `init(rawValue:)` — the identifier would parse back
/// into different components than it was built from, silently. `/` is refused for the same reason
/// `DomainIdentifier` refuses it: it is the other character the framework treats specially, and
/// nothing this product generates needs it.
public struct DriveItemIdentifier: Hashable, Sendable, CustomStringConvertible {
    /// The `driveId` slot for an item in My Drive rather than a shared drive.
    public static let myDrive = "myDrive"
    public static let scheme = "gdrive"
    static let forbidden = CharacterSet(charactersIn: ":/")

    public let domainIdentifier: String
    /// A shared drive id, or `myDrive`.
    public let driveId: String
    public let fileId: String

    public init?(domainIdentifier: String, driveId: String?, fileId: String) {
        let drive = driveId ?? Self.myDrive
        guard
            Self.isUsable(domainIdentifier),
            Self.isUsable(drive),
            Self.isUsable(fileId)
        else { return nil }
        self.domainIdentifier = domainIdentifier
        self.driveId = drive
        self.fileId = fileId
    }

    public init?(rawValue: String) {
        let parts = rawValue.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == Self.scheme else { return nil }
        self.init(
            domainIdentifier: String(parts[1]),
            driveId: String(parts[2]),
            fileId: String(parts[3])
        )
    }

    private static func isUsable(_ component: String) -> Bool {
        !component.isEmpty && component.rangeOfCharacter(from: forbidden) == nil
    }

    public var rawValue: String {
        "\(Self.scheme):\(domainIdentifier):\(driveId):\(fileId)"
    }

    public var description: String { rawValue }

    /// Nil for a My Drive item — the shape the store column takes.
    public var sharedDriveId: String? { driveId == Self.myDrive ? nil : driveId }
}
