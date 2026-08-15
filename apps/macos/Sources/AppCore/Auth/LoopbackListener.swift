import Foundation
import Network

/// Spec R5 — the loopback redirect listener.
///
/// `localhost` is never the redirect host: Google prefers the literal address because
/// `localhost` "may cause issues with client firewalls" (`claude-local.md` §5.1), and R5
/// forbids it outright. A custom URI scheme is not an option either — Google no longer
/// supports one for installed apps.
public protocol LoopbackSession: AnyObject, Sendable {
    var redirectURI: URL { get }
    /// Waits for exactly one request and returns its query items. Throws `.cancelled` on
    /// timeout or cancellation (spec R8).
    func waitForRedirect(timeout: TimeInterval) async throws -> [URLQueryItem]
    func cancel()
}

public protocol LoopbackListening: Sendable {
    func start() async throws -> LoopbackSession
}

public struct NetworkLoopbackListener: LoopbackListening {
    public init() {}

    public func start() async throws -> LoopbackSession {
        let listener = try NWListenerLoopbackSession()
        try await listener.bind()
        return listener
    }
}

/// The page the browser lands on after Google redirects. Self-contained — no network fetch,
/// no font, no stylesheet — because it renders on a loopback origin with nothing behind it.
enum LoopbackResponsePage {
    static let title = "Signed in — return to Scrim"

    static func html(succeeded: Bool) -> String {
        let heading = succeeded ? "You're signed in" : "Sign-in didn't complete"
        let body = succeeded
            ? "Go back to Scrim — it already has what it needs. You can close this tab."
            : "Nothing was changed. Go back to Scrim and try again."
        return """
            <!doctype html>
            <html lang="en"><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>\(title)</title>
            <style>
              :root { color-scheme: light dark; }
              body { margin: 0; min-height: 100vh; display: grid; place-items: center;
                     font: 16px/1.5 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
                     background: \(ScrimTokenHex.paper); color: \(ScrimTokenHex.ink); }
              @media (prefers-color-scheme: dark) { body { background: \(ScrimTokenHex.Dark.paper); color: \(ScrimTokenHex.Dark.ink); } }
              main { max-width: 32rem; padding: 2rem; text-align: center; }
              h1 { font-size: 1.375rem; margin: 0 0 .5rem; letter-spacing: -0.01em; }
              p { margin: 0; color: \(ScrimTokenHex.muted); }
              @media (prefers-color-scheme: dark) { p { color: \(ScrimTokenHex.Dark.muted); } }
            </style></head>
            <body><main><h1>\(heading)</h1><p>\(body)</p></main></body></html>
            """
    }

    static func response(succeeded: Bool) -> Data {
        let body = Data(html(succeeded: succeeded).utf8)
        let header = """
            HTTP/1.1 200 OK\r
            Content-Type: text/html; charset=utf-8\r
            Content-Length: \(body.count)\r
            Cache-Control: no-store\r
            Connection: close\r
            \r

            """
        return Data(header.utf8) + body
    }
}

/// Parses the request line of a minimal HTTP/1.x request. Only the target is read; no header
/// is interpreted, because nothing on a one-shot loopback socket needs to be.
enum LoopbackRequestLine {
    static func queryItems(fromRequest request: String, port: UInt16) -> [URLQueryItem]? {
        guard let firstLine = request.split(separator: "\r\n", omittingEmptySubsequences: false).first else {
            return nil
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else { return nil }
        let target = String(parts[1])
        guard
            let components = URLComponents(
                string: "http://\(OAuthClientConfig.loopbackHost):\(port)\(target)"
            )
        else { return nil }
        return components.queryItems ?? []
    }
}

final class NWListenerLoopbackSession: LoopbackSession, @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "scrim.fledgeling.app.loopback")
    private let lock = NSLock()
    private var boundPort: UInt16 = 0
    private var pending: CheckedContinuation<[URLQueryItem], Error>?
    private var delivered = false
    private var cancelled = false

    init() throws {
        let parameters = NWParameters.tcp
        // Bind the loopback interface only — this socket must never be reachable from another
        // host on the network.
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(OAuthClientConfig.loopbackHost),
            port: .any
        )
        parameters.allowLocalEndpointReuse = true
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw AuthError.loopbackListenerFailed(String(describing: error))
        }
    }

    var redirectURI: URL {
        lock.lock()
        defer { lock.unlock() }
        return AuthorizationURLBuilder.redirectURI(port: boundPort)
    }

    func bind() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = ResumeOnce()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard let self else { return }
                    self.lock.lock()
                    self.boundPort = self.listener.port?.rawValue ?? 0
                    self.lock.unlock()
                    if resumed.claim() { continuation.resume() }
                case .failed(let error):
                    if resumed.claim() {
                        continuation.resume(throwing: AuthError.loopbackListenerFailed(String(describing: error)))
                    }
                case .cancelled:
                    if resumed.claim() {
                        continuation.resume(throwing: AuthError.cancelled)
                    }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: queue)
        }
    }

    func waitForRedirect(timeout: TimeInterval) async throws -> [URLQueryItem] {
        // Spec R8 — an attempt with no redirect inside the timeout ends `.cancelled` and
        // releases the port. The port is never reused by a retry: a fresh session binds a new
        // one, alongside a fresh verifier and state.
        let deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(timeout, 0) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.finish(.failure(AuthError.cancelled))
        }
        defer { deadline.cancel() }

        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(throwing: AuthError.cancelled)
                return
            }
            pending = continuation
            lock.unlock()
        }
    }

    func cancel() {
        finish(.failure(AuthError.cancelled))
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self else { return }
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let port = self.currentPort
            let items = LoopbackRequestLine.queryItems(fromRequest: text, port: port)
            let succeeded = items?.contains { $0.name == "code" } ?? false
            connection.send(
                content: LoopbackResponsePage.response(succeeded: succeeded),
                completion: .contentProcessed { _ in connection.cancel() }
            )
            if let items {
                self.finish(.success(items))
            }
        }
    }

    private var currentPort: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return boundPort
    }

    private func finish(_ result: Result<[URLQueryItem], Error>) {
        lock.lock()
        if delivered {
            lock.unlock()
            return
        }
        delivered = true
        cancelled = true
        let continuation = pending
        pending = nil
        lock.unlock()

        // Exactly one request, then the port goes back (spec R5, R8).
        listener.cancel()
        continuation?.resume(with: result)
    }
}

/// A one-shot claim so a continuation cannot be resumed twice from two state callbacks.
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
