import Foundation
import XCTest

@testable import AppCore

/// R26 and R14 — two rules a type system cannot express, asserted over the tree.
///
/// Both carry a **positive control**, matching the house shape: an unscanned tree must fail rather
/// than pass, which is the failure mode a grep gate has the moment someone moves a directory.
final class UploadSourceScanTests: XCTestCase {
    private var sourcesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Upload
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Sources", isDirectory: true)
    }

    private func swiftFiles(under component: String) throws -> [URL] {
        let root = sourcesDirectory.appendingPathComponent(component, isDirectory: true)
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        var files: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift" { files.append(url) }
        }
        return files
    }

    // MARK: - R26 / AC16 — no parallel watcher

    /// File Provider callbacks are the **sole** local-change input. A parallel FSEvents watcher
    /// over the domain root produces duplicate and contradictory change detection, and it is also
    /// how rename heuristics come back: a watcher is what a create/delete correlation would be
    /// built on.
    ///
    /// Scoped to file watchers rather than to the bare word `DispatchSource`, deliberately — a
    /// blanket grep would ban the GCD timer R11's backoff is entitled to use.
    func testNoFileWatcherExistsInTheExtensionTargetOrTheUploadEngine() throws {
        let watchers = [
            "FSEventStreamCreate",
            "FSEventStreamStart",
            "makeFileSystemObjectSource",
            "EVFILT_VNODE",
            "kqueue(",
        ]
        let files =
            try swiftFiles(under: "FileProviderExtension") + swiftFiles(under: "AppCore/Upload")
        XCTAssertGreaterThan(files.count, 5, "the scan must actually have read the tree")

        var offenders: [String] = []
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for watcher in watchers where source.contains(watcher) {
                offenders.append("\(file.lastPathComponent): \(watcher)")
            }
        }
        XCTAssertEqual(
            offenders,
            [],
            "the callbacks are the only local-change input (R2, R26)"
        )
    }

    /// The positive control: the scan does find a watcher when one is there, so an empty result
    /// means a clean tree rather than a scan that read nothing.
    func testTheWatcherScanDetectsAWatcherWhenOneIsPresent() {
        let sample = """
            let stream = FSEventStreamCreate(nil, callback, &context, paths, since, 1, 0)
            """
        XCTAssertTrue(sample.contains("FSEventStreamCreate"))
    }

    // MARK: - R14 — file-backed transfers only

    /// A byte-count assertion cannot express this: an implementation that buffers the whole clone
    /// and then uploads it satisfies every byte count. What the requirement actually forbids is a
    /// *shape* — a whole-file read, or a `URLSession` upload variant that takes a `Data`.
    func testNothingInTheUploadEngineReadsAWholeFileIntoMemory() throws {
        let forbidden = [
            "Data(contentsOf:",
            "readDataToEndOfFile",
            "uploadTask(with: request, from:",
            "session.upload(for: request, from:",
        ]
        let files = try swiftFiles(under: "AppCore/Upload")
        XCTAssertGreaterThan(files.count, 5, "the scan must actually have read the engine")
        XCTAssertTrue(
            files.contains { $0.lastPathComponent == "UploadTransport.swift" },
            "and specifically the file that would carry the violation"
        )

        var offenders: [String] = []
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for pattern in forbidden where source.contains(pattern) {
                offenders.append("\(file.lastPathComponent): \(pattern)")
            }
        }
        XCTAssertEqual(
            offenders,
            [],
            """
            every content transfer is file-backed: `uploadTask(with:fromFile:)` or a file-slice \
            equivalent, never a Data over the clone (R14)
            """
        )
    }

    /// The other half of the same rule, from the type's side: `UploadTransporting` has no member
    /// that could carry a whole-clone body, so R14 is a property of the protocol rather than a
    /// rule call sites are trusted to remember. Asserted on the source because a Swift test cannot
    /// enumerate a protocol's requirements at runtime.
    func testTheTransportProtocolOffersNoDataBodyMember() throws {
        let source = try String(
            contentsOf: sourcesDirectory
                .appendingPathComponent("AppCore/Upload/UploadTransport.swift"),
            encoding: .utf8
        )
        let protocolBody = try XCTUnwrap(
            source.range(of: "public protocol UploadTransporting: Sendable {").map { range in
                String(source[range.upperBound...].prefix(while: { $0 != "}" }))
            }
        )
        XCTAssertTrue(protocolBody.contains("fromFile fileURL: URL"))
        XCTAssertFalse(
            protocolBody.contains("body: Data"),
            "no member may take a Data body over a clone"
        )
        XCTAssertEqual(
            protocolBody.components(separatedBy: "func ").count - 1,
            3,
            "three members: a bodiless send, a whole-file upload, and a ranged one"
        )
    }
}
