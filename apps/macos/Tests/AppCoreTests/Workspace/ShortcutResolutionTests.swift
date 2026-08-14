import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Clauses 22, 23 and 24 — resolving a Drive shortcut, caching the answer, and the two ways it can
/// be presented.
final class ShortcutResolutionTests: XCTestCase {
    private func makeResolver(
        store: ExtensionStore,
        client: RecordingDriveClient,
        clock: SettableClock
    ) -> ShortcutResolver {
        ShortcutResolver(
            domainId: WorkspaceFixtures.domainId,
            store: store,
            client: client,
            clock: clock
        )
    }

    private func shortcut(
        id: String = "sc-1",
        targetId: String? = "target-1",
        targetMimeType: String? = "application/pdf",
        targetResourceKey: String? = nil,
        webViewLink: String? = "https://drive.google.com/file/d/sc-1/view"
    ) -> DriveFile {
        WorkspaceFixtures.file(
            id: id,
            name: "A shortcut",
            mimeType: DriveMimeType.shortcut,
            webViewLink: webViewLink,
            thumbnailVersion: nil,
            shortcutDetails: DriveShortcutDetails(
                targetId: targetId,
                targetMimeType: targetMimeType,
                targetResourceKey: targetResourceKey
            )
        )
    }

    /// The acceptance criterion. The fixture seeds the stale snapshot into the store directly:
    /// a Drive file's MIME type cannot be mutated in place, so the staleness cannot be produced
    /// through the API.
    func testAStaleTargetMimeTypeIsIgnoredInFavourOfTheLiveFilesGet() async throws {
        let (store, _) = try WorkspaceFixtures.makeStore()
        defer { store.close() }
        let client = RecordingDriveClient()
        let clock = SettableClock()

        // The shortcut's create-time snapshot says PDF. Google documents `targetMimeType` as
        // "a snapshot at creation", and this is what a shortcut whose target was replaced looks
        // like.
        let sc = shortcut(targetMimeType: "application/pdf")
        client.files["target-1"] = WorkspaceFixtures.file(
            id: "target-1",
            name: "Quarterly plan",
            mimeType: WorkspaceFixtures.documentMime
        )
        // A stale resolution already in the store, past its 24 hours, so the resolver must go and
        // ask rather than answer from it.
        try store.upsertShortcutResolution(
            ShortcutResolution(
                domainId: WorkspaceFixtures.domainId,
                shortcutFileId: "sc-1",
                targetFileId: "target-1",
                targetMimeType: "application/pdf",
                resolvedAt: clock.now()
            )
        )
        clock.advance(by: ShortcutResolution.maximumAge + 1)

        let resolver = makeResolver(store: store, client: client, clock: clock)
        let resolution = try await resolver.resolve(shortcut: sc)

        XCTAssertEqual(resolution.targetMimeType, WorkspaceFixtures.documentMime)
        XCTAssertEqual(
            WorkspaceKind.kind(forMimeType: resolution.targetMimeType ?? ""),
            .document,
            "the shortcut presents as a Google Doc, from the live type rather than the snapshot"
        )
    }

    /// Clause 22's cache and its three invalidation triggers. **The last case is the one that
    /// matters**: without it, an implementation that re-resolves on every launch passes every
    /// freshness assertion above it.
    func testTheCacheAnswersUntilOneOfTheThreeTriggersFires() async throws {
        let (store, directory) = try WorkspaceFixtures.makeStore()
        let client = RecordingDriveClient()
        let clock = SettableClock()
        client.files["target-1"] = WorkspaceFixtures.file(
            id: "target-1",
            mimeType: "application/pdf"
        )
        let sc = shortcut()
        var resolver = makeResolver(store: store, client: client, clock: clock)

        _ = try await resolver.resolve(shortcut: sc)
        XCTAssertEqual(client.snapshot().fileGetRequests.count, 1)

        // A warm cache issues nothing on a second enumeration. `files.get` costs 5 units against
        // 325,000 units/min/user, so a per-enumeration resolution is an N+1 the quota cannot take.
        _ = try await resolver.resolve(shortcut: sc)
        XCTAssertEqual(client.snapshot().fileGetRequests.count, 1)

        // Trigger 1 — a `changes.list` delta naming the shortcut.
        XCTAssertEqual(
            try store.invalidateShortcutResolutions(
                domainId: WorkspaceFixtures.domainId,
                fileIds: ["sc-1"]
            ),
            1
        )
        _ = try await resolver.resolve(shortcut: sc)
        XCTAssertEqual(client.snapshot().fileGetRequests.count, 2)

        // Trigger 2 — a delta naming the **target**. Dropping this half would leave a shortcut
        // whose target changed type showing the old class for up to 24 hours.
        XCTAssertEqual(
            try store.invalidateShortcutResolutions(
                domainId: WorkspaceFixtures.domainId,
                fileIds: ["target-1"]
            ),
            1
        )
        _ = try await resolver.resolve(shortcut: sc)
        XCTAssertEqual(client.snapshot().fileGetRequests.count, 3)

        // An unrelated delta invalidates nothing.
        XCTAssertEqual(
            try store.invalidateShortcutResolutions(
                domainId: WorkspaceFixtures.domainId,
                fileIds: ["someone-else"]
            ),
            0
        )
        _ = try await resolver.resolve(shortcut: sc)
        XCTAssertEqual(client.snapshot().fileGetRequests.count, 3)

        // Trigger 3 — age. Just under 24 hours is still fresh.
        clock.advance(by: ShortcutResolution.maximumAge - 1)
        _ = try await resolver.resolve(shortcut: sc)
        XCTAssertEqual(client.snapshot().fileGetRequests.count, 3)
        clock.advance(by: 2)
        _ = try await resolver.resolve(shortcut: sc)
        XCTAssertEqual(client.snapshot().fileGetRequests.count, 4)

        // **And it survives a store reopen.** A cache that lives only in memory re-resolves every
        // shortcut in the domain on every launch, and every freshness assertion above still
        // passes on it.
        store.close()
        let reopened = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        defer { reopened.close() }
        resolver = makeResolver(store: reopened, client: client, clock: clock)
        _ = try await resolver.resolve(shortcut: sc)
        XCTAssertEqual(
            client.snapshot().fileGetRequests.count,
            4,
            "the resolution did not survive a store reopen"
        )
    }

    /// Clause 23 — **both halves**. Asserting the path alone passes on an item that produces no
    /// symlink at all, because the header scopes `symlinkTargetPath` to `public.symlink`.
    func testAnInDomainTargetIsASymlinkWithBothHalvesSet() async throws {
        let (store, _) = try WorkspaceFixtures.makeStore()
        defer { store.close() }
        let client = RecordingDriveClient()
        let clock = SettableClock()
        client.files["target-1"] = WorkspaceFixtures.file(
            id: "target-1",
            mimeType: "application/pdf"
        )
        // In domain: the store has a row for the target.
        try store.upsertItems([
            WorkspaceFixtures.row(
                fileId: "target-1",
                name: "report.pdf",
                mimeType: "application/pdf",
                webViewLink: nil,
                thumbnailVersion: nil
            )
        ])

        let resolver = makeResolver(store: store, client: client, clock: clock)
        let sc = shortcut()
        let resolution = try await resolver.resolve(shortcut: sc)
        let presentation = try resolver.presentation(for: resolution, shortcut: sc)
        XCTAssertEqual(presentation, .symbolicLink(targetFileId: "target-1"))

        let item = EnumeratedItem(
            row: WorkspaceFixtures.row(
                fileId: "sc-1",
                name: "A shortcut",
                mimeType: DriveMimeType.shortcut,
                webViewLink: nil,
                thumbnailVersion: nil,
                isShortcut: true,
                shortcutTargetId: "target-1"
            ),
            domainIdentifier: WorkspaceFixtures.domainIdentifier,
            shortcutPresentation: presentation
        )
        XCTAssertEqual(item.contentType, .symbolicLink)
        XCTAssertNotNil(item.symlinkTargetPath)
        XCTAssertTrue(item.symlinkTargetPath?.contains("target-1") == true)
    }

    /// Clause 24 — a 404 on the target presents the shortcut's own `webViewLink` and **never a
    /// symlink**. A broken alias in Finder is a thing the user has to repair; a link that opens in
    /// the browser is a thing that works.
    func testA404OnTheTargetBecomesAGlinkStubAndNeverABrokenSymlink() async throws {
        let (store, _) = try WorkspaceFixtures.makeStore()
        defer { store.close() }
        let client = RecordingDriveClient()
        client.fileGetFailures["target-1"] = .transient(status: 404, detail: "gone")

        let resolver = makeResolver(store: store, client: client, clock: SettableClock())
        let sc = shortcut()
        let resolution = try await resolver.resolve(shortcut: sc)
        XCTAssertTrue(resolution.isUnresolvable)

        let presentation = try resolver.presentation(for: resolution, shortcut: sc)
        XCTAssertEqual(
            presentation,
            .linkStub(url: "https://drive.google.com/file/d/sc-1/view")
        )

        let item = EnumeratedItem(
            row: WorkspaceFixtures.row(
                fileId: "sc-1",
                name: "A shortcut.glink",
                mimeType: DriveMimeType.shortcut,
                webViewLink: "https://drive.google.com/file/d/sc-1/view",
                thumbnailVersion: nil,
                isShortcut: true,
                shortcutTargetId: "target-1"
            ),
            domainIdentifier: WorkspaceFixtures.domainIdentifier,
            shortcutPresentation: presentation
        )
        XCTAssertNil(
            item.symlinkTargetPath,
            "a symlink to an item the domain does not contain is a broken alias"
        )
        // …and it is a link stub rather than a nondescript blob: the Kind reads as a Drive link,
        // it is not writable, and its size is the link's own bytes rather than the row's.
        XCTAssertEqual(item.contentType.identifier, WorkspaceKind.other.typeIdentifier)
        XCTAssertNotEqual(item.contentType, .symbolicLink)
        XCTAssertFalse(item.fileSystemFlags.contains(.userWritable))
        XCTAssertFalse(item.capabilities.contains(.allowsWriting))
        XCTAssertEqual(
            item.documentSize?.int64Value,
            Int64(
                WorkspaceStub.bytes(
                    url: "https://drive.google.com/file/d/sc-1/view",
                    documentId: "sc-1"
                ).count
            )
        )
    }

    /// A target that resolves but is **not in this domain** is the other door to clause 24, and it
    /// keeps the target's own link rather than the shortcut's.
    func testAnOutOfDomainTargetIsALinkStubToTheTarget() async throws {
        let (store, _) = try WorkspaceFixtures.makeStore()
        defer { store.close() }
        let client = RecordingDriveClient()
        client.files["target-1"] = WorkspaceFixtures.file(
            id: "target-1",
            mimeType: "application/pdf",
            webViewLink: "https://drive.google.com/file/d/target-1/view"
        )
        // No `upsertItems` — the target resolved, but this domain has never enumerated it.

        let resolver = makeResolver(store: store, client: client, clock: SettableClock())
        let sc = shortcut()
        let resolution = try await resolver.resolve(shortcut: sc)
        XCTAssertEqual(
            try resolver.presentation(for: resolution, shortcut: sc),
            .linkStub(url: "https://drive.google.com/file/d/target-1/view")
        )
    }

    /// Clause 22's resource key, sent as `targetId/targetResourceKey`. Without it a link-shared
    /// target 404s and falls through to the `.glink` fallback even though the user can open the
    /// same file in a browser.
    func testResolutionSendsTheTargetsResourceKeyAndOmitsItWhenThereIsNone() async throws {
        let (store, _) = try WorkspaceFixtures.makeStore()
        defer { store.close() }
        let client = RecordingDriveClient()
        client.files["target-1"] = WorkspaceFixtures.file(id: "target-1")
        client.files["target-2"] = WorkspaceFixtures.file(id: "target-2")
        let resolver = makeResolver(store: store, client: client, clock: SettableClock())

        _ = try await resolver.resolve(
            shortcut: shortcut(id: "sc-1", targetId: "target-1", targetResourceKey: "rk-t1")
        )
        _ = try await resolver.resolve(
            shortcut: shortcut(id: "sc-2", targetId: "target-2", targetResourceKey: nil)
        )

        let requests = client.snapshot().fileGetRequests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].resourceKey, "rk-t1")
        XCTAssertNil(requests[1].resourceKey)
    }

    /// A rate limit is **not** a resolution. Caching one would turn a minute of Drive being
    /// unavailable into every shortcut in the domain rendering as a `.glink` stub for 24 hours.
    func testATransientFailureIsNotCachedAsAResolution() async throws {
        let (store, _) = try WorkspaceFixtures.makeStore()
        defer { store.close() }
        let client = RecordingDriveClient()
        client.fileGetFailures["target-1"] = .rateLimited(status: 429, detail: "slow down")
        let resolver = makeResolver(store: store, client: client, clock: SettableClock())

        do {
            _ = try await resolver.resolve(shortcut: shortcut())
            XCTFail("a rate limit must reach the caller")
        } catch {}

        XCTAssertNil(
            try store.shortcutResolution(
                domainId: WorkspaceFixtures.domainId,
                shortcutFileId: "sc-1"
            )
        )
    }

    /// A shortcut with no `targetId` cannot be resolved and never will be — cached as
    /// unresolvable rather than re-requested forever.
    func testAShortcutWithNoTargetIsCachedAsUnresolvableWithNoRequest() async throws {
        let (store, _) = try WorkspaceFixtures.makeStore()
        defer { store.close() }
        let client = RecordingDriveClient()
        let resolver = makeResolver(store: store, client: client, clock: SettableClock())

        let resolution = try await resolver.resolve(shortcut: shortcut(targetId: nil))
        XCTAssertTrue(resolution.isUnresolvable)
        XCTAssertEqual(client.snapshot().fileGetRequests.count, 0)
    }
}
