import Foundation

/// SCR-0017 clause 1's read seam — `files.get` for one file, and nothing else.
///
/// Its own protocol rather than a widening of `DriveListing`, deliberately: every enumeration test
/// in this repo supplies a `DriveListing` double, and adding a member there would break each of
/// them for a call none of them makes. A one-method protocol is also what makes AC7's "zero
/// `files.list` on the conflict path" assertable — the conflict path is handed a type that has no
/// `files.list` to call.
public protocol DriveFileReading: Sendable {
    func getFile(id: String, resourceKeys: [String: String]) async throws -> DriveFile
}

extension DriveClient: DriveFileReading {}
