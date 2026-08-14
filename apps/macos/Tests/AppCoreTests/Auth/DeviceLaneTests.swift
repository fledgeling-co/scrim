import XCTest

@testable import AppCore

/// The device lane of the spec's acceptance criteria, and the one test that binds a real
/// socket. Both are present and explicitly skipped under the default gate, with the reason
/// named — a criterion that cannot run here is parked, not quietly dropped.
final class DeviceLaneTests: XCTestCase {
    /// A14 — after a reboot and a single login-window unlock, the host app's first launch
    /// reads the refresh token and refreshes with no fresh sign-in. This is the check that
    /// `kSecAttrAccessibleAfterFirstUnlock` is genuinely in force.
    ///
    /// Not reachable from `swift test`: it needs a reboot, a signed build, and a real
    /// `$(AppIdentifierPrefix)` team prefix — an unsigned binary has no access group at all,
    /// so a Keychain call here would exercise nothing the attribute assertions (A6) do not
    /// already cover. Recorded in `docs/plans/plan-SCR-0002.md` § Manual checklist.
    func testA14RefreshAfterRebootWithoutFreshSignIn() throws {
        throw XCTSkip(
            "A14 is device-verified: reboot, one login-window unlock, signed build with a real "
                + "team prefix. See docs/plans/plan-SCR-0002.md § Manual checklist."
        )
    }

    /// A15 — sign-in opens the default browser, no in-app web content process appears, and
    /// Google never answers `disallowed_useragent`.
    ///
    /// Not reachable from `swift test`: it needs a signed build, a registered client id and a
    /// real Google account. What is assertable here is that no web-view type exists in the
    /// sources at all, which `testNoInAppWebViewParticipatesInAuthorization` does.
    func testA15SignInOpensTheDefaultBrowser() throws {
        throw XCTSkip(
            "A15 is device-verified: signed build, registered client id, real Google account. "
                + "See docs/plans/plan-SCR-0002.md § Manual checklist."
        )
    }

    /// R7's negative half, which *is* assertable here: nothing in the app links a web view
    /// into the authorization path. Google answers an embedded webview with
    /// `disallowed_useragent`, so this is a build-time guarantee rather than a runtime hope.
    func testNoInAppWebViewParticipatesInAuthorization() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let forbidden = ["WKWebView", "ASWebAuthenticationSession", "SFSafariViewController"]

        let enumerator = try XCTUnwrap(
            FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        )
        var scanned = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            scanned += 1
            // Comment lines are dropped before the scan: naming the forbidden APIs in a
            // doc comment is how the next reader learns *why* they are forbidden, and a
            // guard that punishes the explanation would get the explanation deleted.
            let code = try String(contentsOf: url, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            for symbol in forbidden {
                XCTAssertFalse(
                    code.contains(symbol),
                    "\(url.lastPathComponent) references \(symbol); R7 forbids in-app web content"
                )
            }
        }
        XCTAssertGreaterThan(scanned, 5, "the source scan found almost nothing — check the path")
    }

    /// The real `NWListener` round trip. Off by default: binding a listening socket can raise
    /// a firewall prompt, and a gate that can hang is worse than one that skips. Opt in with
    /// `SCRIM_LOOPBACK_LIVE_TEST=1 swift test`.
    func testLiveLoopbackRoundTrip() async throws {
        guard ProcessInfo.processInfo.environment["SCRIM_LOOPBACK_LIVE_TEST"] == "1" else {
            throw XCTSkip("set SCRIM_LOOPBACK_LIVE_TEST=1 to bind a real 127.0.0.1 listener")
        }

        let session = try await NetworkLoopbackListener().start()
        defer { session.cancel() }

        let redirect = session.redirectURI
        XCTAssertTrue(redirect.absoluteString.hasPrefix("http://127.0.0.1:"))
        XCTAssertFalse(redirect.absoluteString.contains("localhost"))

        async let items = session.waitForRedirect(timeout: 10)

        var callback = URLComponents(url: redirect, resolvingAgainstBaseURL: false)!
        callback.queryItems = [
            URLQueryItem(name: "code", value: "live-code"),
            URLQueryItem(name: "state", value: "live-state"),
        ]
        let (data, _) = try await URLSession.shared.data(from: callback.url!)
        let page = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(page.contains("Scrim") || page.contains("signed in"), page)

        let received = try await items
        XCTAssertEqual(received.first { $0.name == "code" }?.value, "live-code")
        XCTAssertEqual(received.first { $0.name == "state" }?.value, "live-state")
    }

    /// The response page is self-contained — no network fetch of any kind, because it renders
    /// on a loopback origin with nothing behind it.
    func testLoopbackResponsePageIsSelfContained() {
        let page = LoopbackResponsePage.html(succeeded: true)
        XCTAssertFalse(page.contains("http://"))
        XCTAssertFalse(page.contains("https://"))
        XCTAssertFalse(page.contains("<script"))
        XCTAssertTrue(page.contains("Scrim"))
    }

    func testLoopbackRequestLineParsesTheRedirect() {
        let items = LoopbackRequestLine.queryItems(
            fromRequest: "GET /?code=abc&state=xyz HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            port: 51_000
        )
        XCTAssertEqual(items?.first { $0.name == "code" }?.value, "abc")
        XCTAssertEqual(items?.first { $0.name == "state" }?.value, "xyz")
        XCTAssertNil(LoopbackRequestLine.queryItems(fromRequest: "POST / HTTP/1.1", port: 1))
    }
}
