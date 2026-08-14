import Foundation

/// `-[NSExtensionContext openURL:completionHandler:]` — "asks the host to open a URL on the
/// extension's behalf".
///
/// **Not `BrowserOpening`** (SCR-0002's seam), and the difference is the whole of R22: that
/// protocol returns `Void`, and the success flag is exactly what the error branch reads. An
/// `openURL` the system refuses has to show a user-visible error rather than looking like a
/// browser that opened somewhere else.
///
/// `FPUIActionExtensionContext` inherits this method from `NSExtensionContext` and does **not**
/// mark it unavailable, where it does mark `completeRequestReturningItems:` unavailable — so the
/// absence is meaningful rather than an oversight. Whether it actually launches a browser from a
/// view service is still device work: the header not forbidding something is not the same as it
/// working.
public protocol ExtensionURLOpening: Sendable {
    func open(_ url: URL, completion: @escaping @Sendable (Bool) -> Void)
}

/// Records what would have been opened, and can be told to refuse — AC16's other stub.
public final class RecordingURLOpener: ExtensionURLOpening, @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    private let succeeds: Bool

    public init(succeeds: Bool = true) {
        self.succeeds = succeeds
    }

    public func open(_ url: URL, completion: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        // The attempt is recorded whether or not it is permitted: AC8 counts attempts ("exactly
        // one `open` carrying that URL") and AC16 branches on the flag, and collapsing the two
        // would make a refusal indistinguishable from never having tried.
        urls.append(url)
        lock.unlock()
        completion(succeeds)
    }

    public var openedURLs: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}
