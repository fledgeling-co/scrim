import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC15 and AC5 — the two security boundaries, and the reason each is a boundary.
///
/// The GET carries the account's OAuth bearer token, so a request to a host we did not vet hands
/// that token to whoever owns it. *Would pass while broken:* a `contains("google")` test passes
/// `googleusercontent.com.attacker.test`, which is the one host that would actually receive it.
final class ThumbnailHostPolicyTests: XCTestCase {

    func testTheAllowlistIsANamedConstantOfExactlyThreeHosts() {
        XCTAssertEqual(
            ThumbnailHostPolicy.allowedHosts,
            ["googleusercontent.com", "google.com", "googleapis.com"]
        )
    }

    /// Label-boundary matching, both directions. The first two are the hosts a substring or regex
    /// test lets through.
    func testHostMatchingIsOnLabelBoundaries() {
        for hostile in [
            "googleusercontent.com.attacker.test",
            "notgoogle.com",
            "google.com.evil.example",
            "xgoogleapis.com",
            "attacker.test",
            "",
        ] {
            XCTAssertFalse(
                ThumbnailHostPolicy.allows(host: hostile),
                "\(hostile) was allowed"
            )
        }
        for allowed in [
            "googleusercontent.com",
            "lh3.googleusercontent.com",
            "LH3.GoogleUserContent.COM",
            "www.google.com",
            "googleapis.com",
            // A trailing dot is a legal absolute FQDN for the same host.
            "lh3.googleusercontent.com.",
        ] {
            XCTAssertTrue(ThumbnailHostPolicy.allows(host: allowed), "\(allowed) was refused")
        }
    }

    /// `http` is refused: a `thumbnailLink` reached in clear text puts the bearer token on the wire.
    func testPlainHTTPIsRefused() {
        XCTAssertFalse(
            ThumbnailHostPolicy.allows(URL(string: "http://lh3.googleusercontent.com/x")!)
        )
        XCTAssertTrue(
            ThumbnailHostPolicy.allows(URL(string: "https://lh3.googleusercontent.com/x")!)
        )
    }

    /// AC15 — a link at a non-allowlisted host completes as a transient failure with **no request
    /// issued to the foreign host**.
    func testALinkAtAForeignHostIssuesNoRequest() throws {
        let hostile = "https://googleusercontent.com.attacker.test/d/abc"
        let h = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "leaky",
                    thumbnailLink: hostile,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                )
            ]
        )
        defer { h.tearDown() }

        let (_, result) = runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("leaky")])

        XCTAssertEqual(h.transport.requestCount, 0, "the bearer token reached a foreign host")
        XCTAssertEqual(result.itemsWithErrors.count, 1, "R16 — a host rejection is transient")
    }

    /// AC15's redirect half — an allowlisted link that 302s to a foreign host issues no request to
    /// it. The transport reports the refusal; nothing here follows it.
    func testARedirectToAForeignHostIsRefused() throws {
        let transport = ScriptedThumbnailTransport()
        transport.responses = [
            ThumbnailFixtures.allowedLink: [
                .failing(.redirectRefused(host: "attacker.test"))
            ]
        ]
        let h = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "redirected",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                )
            ],
            transport: transport
        )
        defer { h.tearDown() }

        let (_, result) = runBatch(
            h.service,
            identifiers: [ThumbnailFixtures.identifier("redirected")]
        )

        XCTAssertEqual(result.itemsWithErrors.count, 1)
        let error = result.itemsWithErrors.first?.error as NSError?
        XCTAssertEqual(error?.domain, ThumbnailFailure.errorDomain)
        XCTAssertEqual(error?.code, ThumbnailFailure.redirectRefused(host: "x").asNSError.code)
    }

    /// AC15's last clause — an allowlisted link carries the bearer credential on the wire.
    func testAnAllowlistedLinkCarriesTheBearerCredential() throws {
        let h = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "ok",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                )
            ]
        )
        defer { h.tearDown() }

        runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("ok")])

        XCTAssertEqual(h.transport.bearerTokens, ["Bearer token-1"])
    }
}

/// AC5 and R9 — the bytes decide, never the declared type.
final class ImageSignatureTests: XCTestCase {

    func testEveryContainerImageIOReadsIsRecognised() {
        let cases: [(ImageContainer, [UInt8])] = [
            (.png, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
            (.jpeg, [0xFF, 0xD8, 0xFF, 0xE0]),
            (.gif, Array("GIF89a".utf8)),
            (.bmp, [0x42, 0x4D, 0x00, 0x00]),
            (.tiff, [0x49, 0x49, 0x2A, 0x00]),
            (.tiff, [0x4D, 0x4D, 0x00, 0x2A]),
            (.webp, Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBP".utf8)),
            (.heif, [0, 0, 0, 0] + Array("ftyp".utf8) + Array("heic".utf8)),
        ]
        for (expected, bytes) in cases {
            XCTAssertEqual(ImageSignature.container(of: Data(bytes)), expected)
        }
    }

    /// The failures that matter: HTML, an empty body, a truncated header, and a RIFF container that
    /// is not WebP.
    func testNonImageBytesAreRejected() {
        XCTAssertNil(ImageSignature.container(of: ThumbnailFixtures.htmlBytes))
        XCTAssertNil(ImageSignature.container(of: Data()))
        XCTAssertNil(ImageSignature.container(of: Data([0x89])))
        XCTAssertNil(
            ImageSignature.container(of: Data(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVE".utf8)))
        )
    }

    /// AC5 — a `Content-Type` of `image/png` over HTML is still refused, and nothing is cached.
    ///
    /// The transport double never carries a content type at all, which is the structural half: no
    /// declared type reaches `AppCore`, so no code path can consult one.
    func testAnHTMLBodyClaimingToBeAPNGIsRefusedAndNotCached() throws {
        let transport = ScriptedThumbnailTransport()
        transport.responses = [
            ThumbnailFixtures.allowedLink: [
                ScriptedThumbnailResponse(status: 200, body: ThumbnailFixtures.htmlBytes)
            ]
        ]
        let h = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "html",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                )
            ],
            transport: transport
        )
        defer { h.tearDown() }

        let (_, result) = runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("html")])

        XCTAssertEqual(result.itemsWithErrors.count, 1)
        XCTAssertEqual(try h.cache.entryCount(domainId: ThumbnailFixtures.domainId), 0)
    }
}
