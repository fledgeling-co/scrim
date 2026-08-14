import FileProvider
import Foundation
import XCTest

@testable import AppCore

/// **AC14 [D]** — the half of this feature no off-device test can see, committed and explicitly
/// skipped with the reason named rather than deleted.
///
/// A device lane needs a signed build with a real team prefix, the File Provider testing-mode
/// entitlement, a registered domain and a real Drive account. What it would then assert is listed
/// here so nobody re-derives it, and so a reviewer can tell "not run" from "passed".
final class ThumbnailDeviceLaneTests: XCTestCase {

    /// AC14 — browsing a cloud-only folder in icon view shows previews while every item still
    /// reports dataless, asserted **two independent ways**.
    ///
    /// They fail differently, which is why both are required rather than either:
    ///
    /// 1. `SF_DATALESS` via `getattrlist` / `stat -f %Xf` — the *kernel's* view of the file.
    /// 2. Absence from `enumeratorForMaterializedItems()` — the *system's* view of the domain.
    ///
    /// **Not `NSFileProviderItem.isDownloaded`.** `NSFileProviderItem.h` L526–527 says downloaded
    /// and downloading "are ignored" on a replicated extension, so that branch would assert a
    /// property the system does not consume — and would report the same non-signal whatever the code
    /// did. This is the third criterion in the project to lean on it, after SCR-0009 clause 5 and
    /// SCR-0013 AC1.
    ///
    /// **Not `brctl`** either: it manages iCloud CloudDocs and reports nothing about a third-party
    /// File Provider domain.
    func testPreviewsAppearWhileEveryItemStaysDataless() throws {
        throw XCTSkip(
            """
            [DEVICE] AC14 needs a signed, entitled build with a registered domain and a real Drive \
            account. Off device there is no domain for `enumeratorForMaterializedItems()` to \
            enumerate and no replicated file for `getattrlist` to report SF_DATALESS on. Run it by \
            hand: browse a cloud-only folder in icon view, confirm previews render, then assert \
            both `stat -f %Xf` shows SF_DATALESS (0x40000000) and the identifier is absent from \
            `enumeratorForMaterializedItems()`. The account's byte counters must show no content \
            download.
            """
        )
    }

    /// R1's on-device half — whether the system calls `fetchThumbnails` for our domain at all, in
    /// what batch sizes, and which `requestedSize` values it asks for. None of that is observable
    /// from a test process: the system decides it.
    func testTheSystemRequestsThumbnailsForOurDomain() throws {
        throw XCTSkip(
            """
            [DEVICE] Whether Finder issues fetchThumbnails for a registered domain, its batch sizes, \
            and the requestedSize values it asks for are the system's decisions and are only visible \
            with a real domain. The sizes are recorded rather than acted on: no documented Drive \
            parameter requests a thumbnail at a chosen size, so R3a fetches the link unmodified.
            """
        )
    }

    /// The "few tens seconds" batch timeout, and the number A4 is most likely to have to raise.
    func testALargeBatchDoesNotTripTheSystemsCancellationWindow() throws {
        throw XCTSkip(
            """
            [DEVICE] The header warns the system cancels an operation taking "more than a few tens \
            seconds". At maxInFlightThumbnails = 2 a 200-item icon-view batch cannot plausibly \
            finish inside that window, and only a device can measure where the line is. R18's \
            per-item completion means partial results still land and are cached, and R21 guarantees \
            a clean cancellation, so the next batch starts warm — but the default is the one most \
            likely to move once measured (A4).
            """
        )
    }

    /// Whether the system negatively caches a `(nil, nil)` result — the spec's Open question 3,
    /// deliberately unresolved.
    func testANilResultIsNotCachedUntilContentVersionMoves() throws {
        throw XCTSkip(
            """
            [DEVICE] The header documents a system-side thumbnail cache invalidated on \
            itemVersion.contentVersion, but not whether a (nil, nil) result is cached at all. R16 \
            (transient → NSError) and R15 (genuine absence → (nil, nil)) are the low-cost safer \
            reading rather than an established mechanism; this check is what would confirm or kill \
            A3. Recovery after a network outage repopulating previews without a content change is \
            the observable.
            """
        )
    }

    /// Whether `requestDownloadForItem` arrives as a system request — the flag that decides whether
    /// SCR-0015's pin queue freezes previews.
    func testAPinQueueDownloadArrivesAsASystemRequest() throws {
        throw XCTSkip(
            """
            [DEVICE] R14 freezes only on an in-flight fetchContents with isSystemRequest == false. \
            If requestDownloadForItem arrives as non-system, a Keep Offline of 10,000 blobs would \
            blank gallery view for its whole duration and SCR-0015 must expose an explicit pin-queue \
            count instead. Only a registered domain can answer it.
            """
        )
    }

    /// R5's redirect chain, and the link's real lifetime.
    func testTheRealThumbnailLinkRedirectChainStaysInsideTheAllowlist() throws {
        throw XCTSkip(
            """
            [DEVICE/NETWORK] The actual lifetime of a thumbnailLink, whether expiry presents as 403 \
            or 404, and what hosts a real redirect chain traverses are facts about Google's CDN. The \
            allowlist and the redirect refusal are asserted structurally in \
            ThumbnailHostPolicyTests; whether a legitimate link ever needs a host outside the three \
            allowed is what this would measure.
            """
        )
    }
}
