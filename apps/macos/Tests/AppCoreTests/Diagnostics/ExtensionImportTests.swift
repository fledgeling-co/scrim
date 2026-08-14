import Foundation
import XCTest

@testable import AppCore

/// R22 — what the extension has to do when a rebuild's `importDomain` reaches it.
///
/// Asserted over the committed source rather than by instantiating the extension: the principal
/// class is only ever constructed by the system, with a `NSFileProviderDomain` that cannot be
/// built with arbitrary state, and `AppCoreTests` does not link that target. What can be checked
/// here is that the method exists and completes, which is the half of R22 this build can honour.
final class ExtensionImportTests: XCTestCase {
    private var extensionSource: String {
        get throws {
            let url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()  // Diagnostics
                .deletingLastPathComponent()  // AppCoreTests
                .deletingLastPathComponent()  // Tests
                .deletingLastPathComponent()  // apps/macos
                .appendingPathComponent("Sources/FileProviderExtension/FileProviderExtension.swift")
            return try String(contentsOf: url, encoding: .utf8)
        }
    }

    /// R22, second half — `importDidFinishWithCompletionHandler:` is implemented, and it calls its
    /// completion handler. An import that never reports finishing leaves SCR-0014's step (i)
    /// waiting forever, so the marker is never cleared and the domain is never reconnected.
    func testTheExtensionImplementsImportDidFinishAndCallsBack() throws {
        let source = try extensionSource
        // The control: the read found the principal class.
        XCTAssertTrue(
            source.contains("NSFileProviderReplicatedExtension"),
            "the read did not find the extension's principal class"
        )
        XCTAssertTrue(
            source.contains("func importDidFinish(completionHandler:"),
            "R22 — the import-finished callback must exist"
        )
        let body = source.components(separatedBy: "func importDidFinish(completionHandler:")
        XCTAssertEqual(body.count, 2, "exactly one implementation")
        XCTAssertTrue(
            body[1].contains("completionHandler()"),
            "an implementation that never calls back is worse than none"
        )
    }

    /// R22, first half — **parked, and the reason is named.**
    ///
    /// "Returning the existing item's identifier for a match rather than creating a duplicate in
    /// Drive" needs an item lookup and a Drive create path. Neither exists in this build:
    /// `createItem` returns `NSFeatureUnsupportedError` by design (SCR-0004 R1), and item
    /// behaviour belongs to SCR-0005, SCR-0006 and SCR-0007. Implementing a matcher here would
    /// mean inventing the store lookup those features own, and it would be untested against the
    /// only thing that can produce the flag — a real `importDomain` on a device.
    ///
    /// The test stays present and skipped so the obligation is visible in the suite rather than
    /// only in a spec paragraph.
    func testCreateItemMatchesRatherThanDuplicatingWhenMayAlreadyExistIsSet() throws {
        let source = try extensionSource
        XCTAssertTrue(
            source.contains("NSFeatureUnsupportedError"),
            "the premise of this skip is that item behaviour is still unimplemented"
        )
        throw XCTSkip(
            """
            R22's duplicate-matching arm is not implementable in this build. `createItem` returns \
            NSFeatureUnsupportedError by SCR-0004's design and the item store it would have to \
            consult is SCR-0005/0006/0007's. The flag it responds to \
            (NSFileProviderCreateItemMayAlreadyExist) is only ever set by a real importDomain on a \
            registered domain, so there is also no way to exercise a matcher here. Carry this to \
            whichever of those specs implements createItem.
            """
        )
    }
}
