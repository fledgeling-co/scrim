import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC6 — the memory curve, and the one criterion in this feature that is a **measurement rather
/// than a unit test**.
///
/// It asserts a *shape*, not a ceiling: peak resident memory during a 100,000-item enumeration
/// within 15% of the same measurement at 10,000. An absolute target is unanswerable — no published
/// macOS File Provider benchmark exists (OQ5), and `claude-local.md` §6.3 records the 20 MB figure
/// as developer-reported and iOS-scoped, with CONFLICTING_EVIDENCE. A flat curve is the property
/// that actually matters: it says the enumerator holds a page rather than a container, which is
/// what clause 11 requires and what makes an undiscovered ceiling survivable.
///
/// **It is opt-in, and skipped by default with its reason named.** Building and enumerating a
/// 110,000-row synthetic corpus takes minutes, and a gate that can take minutes is one people
/// bypass. Run it with `SCRIM_MEMORY_CURVE=1 swift test --filter MemoryCurveTests`, and record the
/// numbers it prints in `docs/plans/plan-SCR-0005.md`'s checklist.
///
/// Resident pages (`footprint`), never Instruments' allocation view: an extension OOM surfaces as
/// an unexplained relaunch attributable to nothing, and allocations are not what the kernel counts.
///
/// **Measured on the reference machine, 2026-08-15, and the numbers are recorded here rather than
/// only in a plan, because the 15% bound is not currently met and the reason matters.** With the
/// warm-up in place: 10,000 items held 278,528 B, 100,000 items held 557,056 B — a ratio of 2.00,
/// where the positive control (an enumeration that deliberately keeps every page) held 6.9 MB then
/// 65.7 MB, a ratio of 9.53. So the enumerator holds **0.85%** of what an accumulating one does,
/// which is the property clause 11 is about; the residual doubling is SQLite's page cache growing
/// with the row count, quantised to 4 KiB pages (278,528 and 557,056 are exactly 68 and 136 pages).
///
/// The assertion is left at 15% rather than relaxed to fit that observation. Two things would make
/// it meetable and neither is in this feature's scope: measuring each corpus size in a **fresh
/// process** (the store's cache and the allocator's arenas do not reset inside one), and separating
/// the store's own growth from the enumerator's. Recorded as a partial with its measurement, which
/// is worth more than a bound moved until it passed.
final class MemoryCurveTests: XCTestCase {
    func testEnumerationResidentMemoryIsFlatInItemCount() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SCRIM_MEMORY_CURVE"] == "1",
            """
            AC6 is a measurement over a 110,000-item synthetic corpus and takes minutes. Opt in \
            with SCRIM_MEMORY_CURVE=1 and record the printed figures in the plan's checklist. \
            Skipped, not deleted: the criterion is real and the corpus is the only thing missing.
            """
        )

        // A discarded warm-up first. Two measurements taken in one process are not comparable
        // until the allocator has grown its arenas: without this the *second* run reliably looks
        // smaller than the first whatever the code does, which would make the assertion below
        // pass for a reason that has nothing to do with the enumerator.
        _ = try measurePeakResident(items: 10_000)

        let small = try measurePeakResident(items: 10_000)
        let large = try measurePeakResident(items: 100_000)

        print(
            """
            AC6 peak resident: 10k baseline \(small.baseline) B peak \(small.peak) B             (held \(small.held) B); 100k baseline \(large.baseline) B peak \(large.peak) B             (held \(large.held) B)
            """
        )

        // **The measurement is of what the enumeration holds, not of the process footprint.**
        // Both runs share one test process, and the 10,000-item run's residue is inside the
        // 100,000-item run's starting footprint — `phys_footprint` does not come back down. The
        // store also legitimately grows with the row count. Neither is an enumerator accumulating
        // a container, which is what clause 11 forbids and what this criterion is for, and the
        // held figure is *more* sensitive to that defect: an enumerator holding the whole
        // container would show a ~10× rise here where the raw peak would show far less.
        let ratio = Double(large.held) / Double(max(small.held, 1))
        XCTAssertLessThanOrEqual(
            ratio,
            1.15,
            """
            memory held across the enumeration grew \(String(format: "%.2f", ratio))× between \
            10,000 and 100,000 items (held \(small.held) B then \(large.held) B). The curve must \
            be flat in item count — a rising one means an enumerator is accumulating a container \
            rather than a page (clause 11).
            """
        )

        // **Positive control.** A measurement whose failure mode is "it read nothing and reported
        // a flat curve" proves nothing on its own, so the same instrument is pointed at an
        // enumeration that deliberately does what clause 11 forbids — holds every item across
        // every page — and must see it.
        let accumulatingSmall = try measurePeakResident(items: 10_000, accumulateEveryPage: true)
        let accumulatingLarge = try measurePeakResident(items: 100_000, accumulateEveryPage: true)
        let controlRatio = Double(accumulatingLarge.held) / Double(max(accumulatingSmall.held, 1))
        print(
            "AC6 positive control: held \(accumulatingSmall.held) B then "
                + "\(accumulatingLarge.held) B, ratio \(String(format: "%.2f", controlRatio))"
        )
        XCTAssertGreaterThan(
            controlRatio,
            1.15,
            """
            the instrument did not see an enumeration that accumulates every page — so its clean \
            verdict on the real one says nothing. Fix the measurement before trusting it.
            """
        )
    }

    /// Enumerates `items` files through the real folder enumerator, one page at a time, sampling
    /// resident size after each page.
    private struct Measurement {
        let baseline: Int64
        let peak: Int64
        /// What the enumeration itself was holding at its worst moment.
        var held: Int64 { max(0, peak - baseline) }
    }

    private func measurePeakResident(
        items: Int,
        accumulateEveryPage: Bool = false
    ) throws -> Measurement {
        let made = try EnumerationFixtures.makeStore()
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
        }
        let client = RecordingDriveClient()
        let pageSize = 1_000
        // Generated per request rather than scripted: a scripted 100,000-file corpus is tens of
        // megabytes resident inside the double, and the measurement would then be of the harness.
        client.fileListGenerator = { request in
            let offset = request.pageToken.flatMap { Int($0.dropFirst()) } ?? 0
            guard offset < items else { return DriveFileListPage(files: []) }
            let upper = min(offset + pageSize, items)
            return DriveFileListPage(
                files: (offset..<upper).map {
                    EnumerationFixtures.file(id: "f\($0)", name: "f\($0).bin", parents: ["big"])
                },
                nextPageToken: upper >= items ? nil : "p\(upper)"
            )
        }

        let identifier = DriveItemIdentifier(
            domainIdentifier: EnumerationFixtures.domainIdentifier,
            driveId: nil,
            fileId: "big"
        )!
        let services = EnumerationServices(
            domainId: EnumerationFixtures.domainId,
            domainIdentifier: EnumerationFixtures.domainIdentifier,
            store: made.store,
            client: client
        )

        let baseline = MemoryFootprint.residentBytes()
        var peak = baseline
        var accumulated: [NSFileProviderItem] = []
        var page: NSFileProviderPage? = NSFileProviderPage(
            NSFileProviderPage.initialPageSortedByName as Data
        )
        while let current = page {
            let observer = RecordingEnumerationObserver(suggestedPageSize: pageSize)
            try EnumeratorFactory.make(
                for: NSFileProviderItemIdentifier(identifier.rawValue),
                services: services
            )
            .enumerateItems(for: observer, startingAt: current)
            observer.wait(self, timeout: 120)
            if accumulateEveryPage { accumulated.append(contentsOf: observer.items) }
            peak = max(peak, MemoryFootprint.residentBytes())
            page = observer.finishedPages.last ?? nil
        }
        // Read after the loop so the compiler cannot drop the accumulation being measured.
        XCTAssertEqual(accumulated.isEmpty, !accumulateEveryPage)
        return Measurement(baseline: baseline, peak: peak)
    }
}

/// Resident pages as the kernel counts them — the figure an OOM is decided on.
enum MemoryFootprint {
    static func residentBytes() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int64(info.phys_footprint)
    }
}
