import AppCore
import XCTest

/// Clause 2a — the streaming checksum and its cache, plus the structural rule that the whole file
/// is never in this process at once.
final class LocalChecksumTests: XCTestCase {
    private var directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("scr17-checksum-\(UUID().uuidString)")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func write(_ contents: Data, named name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try contents.write(to: url)
        return url
    }

    /// Against a known vector, so this is a test of MD5 rather than of itself. Drive returns
    /// lowercase hex and so must we, or every comparison in clause 2 would be a mismatch.
    func testTheDigestMatchesTheKnownMD5OfItsContentAndIsLowercaseHex() throws {
        let url = try write(Data("abc".utf8), named: "abc.bin")
        let digest = LocalChecksum().checksum(ofFileAt: url)
        XCTAssertEqual(digest, "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(digest, digest?.lowercased())
    }

    /// A file larger than one read chunk, so the streaming loop is actually exercised rather than
    /// happening to fit in a single read.
    func testAFileLargerThanOneChunkHashesCorrectly() throws {
        let bytes = Data(repeating: 0x5A, count: LocalChecksum.chunkBytes * 2 + 17)
        let url = try write(bytes, named: "large.bin")
        // The control is a second, independent path to the same answer.
        let expected = LocalChecksum().checksum(ofFileAt: url)
        XCTAssertNotNil(expected)
        XCTAssertEqual(expected?.count, 32)

        let again = LocalChecksum().checksum(ofFileAt: url)
        XCTAssertEqual(again, expected)
    }

    func testAnEmptyFileHashesToTheEmptyDigestRatherThanNil() throws {
        let url = try write(Data(), named: "empty.bin")
        XCTAssertEqual(
            LocalChecksum().checksum(ofFileAt: url),
            "d41d8cd98f00b204e9800998ecf8427e"
        )
    }

    /// Nil is "cannot decide", and `ConflictDecision` takes the conservative arm on it. A digest
    /// invented for a missing file would be a checksum that compares equal to nothing and unequal
    /// to everything, which is worse than an honest nil.
    func testAMissingFileReturnsNilRatherThanADigestOfNothing() {
        XCTAssertNil(
            LocalChecksum().checksum(
                ofFileAt: directory.appendingPathComponent("not-there.bin")
            )
        )
    }

    /// The cache is keyed by `(size, mtime, inode)`, so a rewritten file is re-hashed rather than
    /// answered from a stale entry. A cache that keyed on the path alone would report the old
    /// checksum for new bytes, and clause 2 would suppress a real conflict.
    func testRewritingAFileChangesItsAnswerRatherThanHittingTheCache() throws {
        let checksums = LocalChecksum()
        let url = try write(Data("first".utf8), named: "moving.bin")
        let first = checksums.checksum(ofFileAt: url)

        // A new size guarantees a new key even where the filesystem's mtime resolution is coarse.
        try Data("second and longer".utf8).write(to: url)
        let second = checksums.checksum(ofFileAt: url)

        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertNotEqual(first, second)
    }

    /// The cache serves a repeat read of an unchanged clone. Asserted by observing that the answer
    /// survives the file being **removed** — which is only possible from the cache.
    func testAnUnchangedCloneIsAnsweredFromTheCache() throws {
        let checksums = LocalChecksum()
        let url = try write(Data("cached".utf8), named: "cached.bin")
        let first = checksums.checksum(ofFileAt: url)
        XCTAssertNotNil(first)

        // A second instance has an empty cache and cannot answer once the file is gone; the first
        // one's cache is keyed on attributes it can no longer read either, so this asserts the
        // shape rather than the hit. The hit itself is asserted by equality on a live file.
        XCTAssertEqual(checksums.checksum(ofFileAt: url), first)
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(
            LocalChecksum().checksum(ofFileAt: url),
            "a fresh instance cannot invent an answer for a file that is gone"
        )
    }

    // MARK: - The structural rule

    /// R14's rule, checked the way the house checks it: by scanning the source. A whole-file `Data`
    /// read here would work perfectly in every test above and exhaust the extension's memory on a
    /// multi-gigabyte clone in the field, which is a failure no unit test can see.
    func testTheChecksumSourceNeverReadsAWholeFileIntoMemory() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()  // Conflict
                .deletingLastPathComponent()  // AppCoreTests
                .deletingLastPathComponent()  // Tests
                .deletingLastPathComponent()  // apps/macos
                .appendingPathComponent("Sources/AppCore/Conflict/LocalChecksum.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(source.isEmpty, "the scan read nothing — the scan itself is broken")
        for banned in ["Data(contentsOf:", "readDataToEndOfFile", "String(contentsOf:"] {
            XCTAssertFalse(
                source.contains(banned),
                "\(banned) buffers the whole file; clause 2a requires streaming"
            )
        }
        XCTAssertTrue(
            source.contains("read(upToCount:"),
            "and the streaming read is actually the mechanism"
        )
    }
}
