import AppKit
import Foundation

/// Spec R7 — sign-in leaves the app for the user's default browser.
///
/// No `WKWebView` and no `ASWebAuthenticationSession` participate: Google answers an embedded
/// webview with `disallowed_useragent` (`openai-gpt56.md` §1.11), and `onboarding-connect.html`
/// treats the hand-off as the security property it is rather than apologising for a redirect.
public protocol BrowserOpening: Sendable {
    func open(_ url: URL)
}

public struct SystemBrowser: BrowserOpening {
    public init() {}

    public func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}

/// Records what would have been opened, for tests and previews.
public final class RecordingBrowser: BrowserOpening, @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    public init() {}

    public func open(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        urls.append(url)
    }

    public var openedURLs: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}
