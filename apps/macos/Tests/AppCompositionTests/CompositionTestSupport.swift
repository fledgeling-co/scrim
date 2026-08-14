import Foundation
import XCTest

/// Shared scaffolding for the composition lane.
enum CompositionTestSupport {
    static func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppCompositionTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Repo-root-relative, derived from this file's own location rather than the working
    /// directory, which `swift test` does not guarantee.
    static func repositoryFile(_ relativePath: String) -> URL {
        // .../apps/macos/Tests/AppCompositionTests/CompositionTestSupport.swift
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url = url.deletingLastPathComponent() }  // -> repo root
        return url.appendingPathComponent(relativePath)
    }
}

class CompositionTestCase: XCTestCase {
    private(set) var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = try CompositionTestSupport.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        try super.tearDownWithError()
    }
}
