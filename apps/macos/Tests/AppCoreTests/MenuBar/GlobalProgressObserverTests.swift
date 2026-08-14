import XCTest

@testable import AppCore

/// AC3 — the observer, not the caller, owns the `Progress` lifetime (clause 5).
///
/// Failing to retain `globalProgress` produces a menu bar that never moves and looks like a sync
/// failure. This is the assertable form of that rule: the framework's own KVO delivery is out of a
/// unit test's reach and is AC14's device check.
final class GlobalProgressObserverTests: XCTestCase {
    func testTheObserverKeepsItsProgressObjectsAliveAfterEveryCallerReferenceIsDropped() {
        weak var weakDownload: Progress?
        weak var weakUpload: Progress?
        var observer: GlobalProgressObserver?
        var source: FakeProgressSource?

        // A scope, so the strong references really do go away.
        do {
            let download = Progress(totalUnitCount: 1_000)
            download.completedUnitCount = 100
            let upload = Progress(totalUnitCount: 500)
            upload.completedUnitCount = 50
            weakDownload = download
            weakUpload = upload

            source = FakeProgressSource(progresses: [
                "d#downloading": download,
                "d#uploading": upload,
            ])
            observer = GlobalProgressObserver(domainIDs: ["d"], provider: source!)
        }
        // Drop the provider's copies too, so nothing outside the observer holds them.
        source?.dropReferences()
        source = nil
        autoreleasepool {}

        // If the observer had used a computed property or a weak handle, these would be nil.
        let download = try? XCTUnwrap(weakDownload)
        let upload = try? XCTUnwrap(weakUpload)
        XCTAssertNotNil(download, "the observer must own the download progress")
        XCTAssertNotNil(upload, "the observer must own the upload progress")

        let before = observer?.readouts(at: Date()) ?? []
        XCTAssertEqual(before.count, 2)

        // Mutate through the only remaining handle and confirm the readout moved.
        download?.completedUnitCount = 900
        let after = observer?.readouts(at: Date()) ?? []
        XCTAssertEqual(
            after.first(where: { $0.kind == .downloading })?.completedUnitCount,
            900,
            "a readout built from a retained handle changes when the handle changes"
        )
        XCTAssertNotEqual(before, after)

        observer = nil
    }

    func testOneHandlePerDomainPerKind() {
        let source = FakeProgressSource(progresses: [
            "a#downloading": Progress(totalUnitCount: 1),
            "a#uploading": Progress(totalUnitCount: 1),
            "b#downloading": Progress(totalUnitCount: 1),
            "b#uploading": Progress(totalUnitCount: 1),
        ])
        let observer = GlobalProgressObserver(domainIDs: ["a", "b"], provider: source)
        let readouts = observer.readouts(at: Date())
        XCTAssertEqual(Set(readouts.map(\.id)).count, 4)
        XCTAssertEqual(observer.readouts(forDomain: "a", at: Date()).count, 2)
    }

    /// A provider that throws for one domain must not cost the whole readout — a single
    /// unavailable domain is not a reason for the menu bar to go blank.
    func testAnUnavailableDomainDoesNotFailTheOthers() {
        let source = FakeProgressSource(progresses: [
            "a#downloading": Progress(totalUnitCount: 1),
            "a#uploading": Progress(totalUnitCount: 1),
        ])
        let observer = GlobalProgressObserver(domainIDs: ["a", "missing"], provider: source)
        XCTAssertEqual(observer.readouts(at: Date()).count, 2)
    }

    func testKVOOnARetainedProgressCallsTheChangeHandler() {
        let progress = Progress(totalUnitCount: 100)
        let source = FakeProgressSource(progresses: ["d#downloading": progress])
        let observer = GlobalProgressObserver(domainIDs: ["d"], provider: source)

        let changed = expectation(description: "change handler fires")
        changed.assertForOverFulfill = false
        observer.onChange { changed.fulfill() }
        progress.completedUnitCount = 42

        wait(for: [changed], timeout: 2)
    }
}
