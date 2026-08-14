import Foundation
import XCTest

@testable import AppCore

/// Acceptance 2 and 10 — where a download is staged, and what the crash sweep is allowed to
/// delete.
final class StagingTests: XCTestCase {
    private var directories: [URL] = []
    private var mountedVolumes: [String] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        for device in mountedVolumes { RAMDisk.eject(device) }
        mountedVolumes = []
        super.tearDown()
    }

    private func makeDirectory() throws -> URL {
        let directory = try FetchFixtures.makeStagingDirectory()
        directories.append(directory)
        return directory
    }

    // MARK: - Clause 2, the filename

    func testTheStagingFilenameCarriesTheSweepablePrefix() {
        let name = StagingLocation.filename(fileId: "1AbC_-xyz")
        XCTAssertTrue(name.hasPrefix("fetch-"), name)
        XCTAssertTrue(name.hasSuffix(".partial"), name)
        XCTAssertTrue(name.contains("1AbC_-xyz"), name)
        XCTAssertTrue(StagingLocation.isStagingFilename(name))
    }

    /// Two fetches of the same file must not collide — the uuid is what makes clause 13's
    /// concurrent invocations safe.
    func testTwoStagingFilenamesForOneFileIdDiffer() {
        let first = StagingLocation.filename(fileId: "same")
        let second = StagingLocation.filename(fileId: "same")
        XCTAssertNotEqual(first, second)
    }

    /// A file id is a path component here. One carrying a separator would escape the directory,
    /// which is the one way a staging path could land outside the injected volume by accident.
    func testAFileIdThatWouldEscapeTheDirectoryIsReducedToOneComponent() throws {
        let directory = try makeDirectory()
        let staged = try StagingLocation.create(in: directory, fileId: "../../etc/passwd")
        defer { staged.discard() }
        XCTAssertEqual(staged.url.deletingLastPathComponent().path, directory.path)
        XCTAssertFalse(staged.url.lastPathComponent.contains("/"))
    }

    // MARK: - Acceptance 2, the volume

    /// **The assertion the spec insists on.** Comparing the staged file's parent against
    /// `temporaryDirectoryURL()` would be a tautology; comparing its *volume* against a directory
    /// deliberately mounted somewhere else is not — this fails if the implementation stages
    /// anywhere but the directory it was handed.
    func testStagingLandsOnTheInjectedDirectorysVolumeAndNotTheProcessTemporaryOne() throws {
        guard let disk = RAMDisk.mount(megabytes: 16) else {
            throw XCTSkip(
                """
                A separate volume could not be mounted here (hdiutil/diskutil unavailable or \
                refused), so the volume half of acceptance 2 cannot run. The directory half below \
                still ran. Skipped rather than weakened: comparing against \
                NSTemporaryDirectory() alone is the tautology the criterion exists to avoid.
                """
            )
        }
        mountedVolumes.append(disk.device)

        let staged = try StagingLocation.create(in: disk.mountPoint, fileId: "file-1")
        defer { staged.discard() }

        XCTAssertEqual(staged.url.deletingLastPathComponent().path, disk.mountPoint.path)
        let stagedVolume = try volumeIdentifier(of: staged.url)
        let injectedVolume = try volumeIdentifier(of: disk.mountPoint)
        let processTemporaryVolume = try volumeIdentifier(
            of: URL(fileURLWithPath: NSTemporaryDirectory())
        )
        XCTAssertEqual(stagedVolume, injectedVolume)
        XCTAssertNotEqual(
            stagedVolume,
            processTemporaryVolume,
            """
            the staged file shares a volume with NSTemporaryDirectory(), which means the injected \
            directory was not used — the same-volume trap this criterion exists for.
            """
        )
    }

    private func volumeIdentifier(of url: URL) throws -> Int {
        var stat = stat()
        guard lstat(url.path, &stat) == 0 else {
            throw XCTSkip("could not stat \(url.path)")
        }
        return Int(stat.st_dev)
    }

    // MARK: - Acceptance 10, the sweep

    func testTheSweepRemovesAnUnlockedStagingFileAndLeavesEverythingElse() throws {
        let directory = try makeDirectory()
        let manager = FileManager.default

        let orphan = directory.appendingPathComponent("fetch-abc-\(UUID().uuidString).partial")
        let live = directory.appendingPathComponent("fetch-def-\(UUID().uuidString).partial")
        let upload = directory.appendingPathComponent("upload-ghi-1.staging")
        for url in [orphan, live, upload] {
            XCTAssertTrue(manager.createFile(atPath: url.path, contents: Data("x".utf8)))
        }
        // Clause 12 — modification dates are irrelevant to the outcome, so all three are planted
        // with a current one. A sweep that used an age threshold would delete the live file here.
        let now = Date()
        for url in [orphan, live, upload] {
            try manager.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        }

        let descriptor = open(live.path, O_RDONLY)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        defer {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }

        let outcome = StagingSweeper.sweep(directory: directory)

        XCTAssertEqual(outcome.removed.map(\.lastPathComponent), [orphan.lastPathComponent])
        XCTAssertEqual(outcome.locked.map(\.lastPathComponent), [live.lastPathComponent])
        XCTAssertEqual(outcome.ignored.map(\.lastPathComponent), [upload.lastPathComponent])
        XCTAssertFalse(manager.fileExists(atPath: orphan.path))
        XCTAssertTrue(manager.fileExists(atPath: live.path))
        XCTAssertTrue(manager.fileExists(atPath: upload.path))
    }

    /// A live fetch's own staging file is never deletable, however long the transfer runs — which
    /// is the property a modification-date threshold could not express for a ≥5 GB download.
    func testAStagedFileHeldByAFetchSurvivesTheSweep() throws {
        let directory = try makeDirectory()
        let staged = try StagingLocation.create(in: directory, fileId: "in-flight")
        let outcome = StagingSweeper.sweep(directory: directory)
        XCTAssertEqual(
            outcome.locked.map(\.lastPathComponent),
            [staged.url.lastPathComponent]
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.url.path))

        // …and once the fetch finishes and releases, the same sweep takes it.
        staged.releaseLock()
        let second = StagingSweeper.sweep(directory: directory)
        XCTAssertEqual(
            second.removed.map(\.lastPathComponent),
            [staged.url.lastPathComponent]
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.url.path))
    }

    func testDiscardRemovesTheStagingFile() throws {
        let directory = try makeDirectory()
        let staged = try StagingLocation.create(in: directory, fileId: "gone")
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.url.path))
        staged.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.url.path))
    }
}

/// A scratch volume, so acceptance 2's assertion is about a volume rather than about a path.
///
/// A RAM disk needs no privileges and leaves nothing behind once ejected. Everything here returns
/// nil rather than throwing on failure: a machine where `diskutil` refuses is a skipped criterion,
/// not a failed one.
enum RAMDisk {
    struct Mounted {
        let device: String
        let mountPoint: URL
    }

    static func mount(megabytes: Int) -> Mounted? {
        let sectors = megabytes * 2048
        guard let device = run("/usr/bin/hdiutil", ["attach", "-nomount", "ram://\(sectors)"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ").first.map(String.init)
        else { return nil }
        let name = "ScrimFetch\(UUID().uuidString.prefix(8))"
        guard run("/usr/sbin/diskutil", ["eraseVolume", "HFS+", name, device]) != nil else {
            eject(device)
            return nil
        }
        let mountPoint = URL(fileURLWithPath: "/Volumes/\(name)", isDirectory: true)
        guard FileManager.default.fileExists(atPath: mountPoint.path) else {
            eject(device)
            return nil
        }
        return Mounted(device: device, mountPoint: mountPoint)
    }

    static func eject(_ device: String) {
        _ = run("/usr/sbin/diskutil", ["eject", device])
    }

    private static func run(_ path: String, _ arguments: [String]) -> String? {
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
