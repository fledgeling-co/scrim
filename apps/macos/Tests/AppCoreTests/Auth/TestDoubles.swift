import Foundation
import XCTest

@testable import AppCore

// MARK: - HTTP

final class StubHTTPClient: HTTPPerforming, @unchecked Sendable {
    enum Outcome {
        case response(status: Int, body: Data)
        case failure(Error)
    }

    private let lock = NSLock()
    private var outcomes: [Outcome]
    private var requests: [HTTPRequest] = []

    init(_ outcomes: [Outcome] = []) {
        self.outcomes = outcomes
    }

    var recordedRequests: [HTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    var requestCount: Int { recordedRequests.count }

    func enqueue(_ outcome: Outcome) {
        lock.lock()
        defer { lock.unlock() }
        outcomes.append(outcome)
    }

    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.lock()
        requests.append(request)
        let outcome = outcomes.isEmpty ? nil : outcomes.removeFirst()
        lock.unlock()

        guard let outcome else {
            throw AuthError.transient(.unrecognised(status: 0, code: "stub-exhausted"))
        }
        switch outcome {
        case .response(let status, let body):
            return HTTPResponse(status: status, body: body)
        case .failure(let error):
            throw error
        }
    }
}

enum TokenFixtures {
    static let accountID = "112233445566778899000"
    static let email = "luke@work.com"
    /// SCR-0004 R2 — every account record carries one. Fixed rather than minted per call so an
    /// assertion about a record can be an assertion about equality.
    static let domainIdentifier = DomainIdentifier(rawValue: "11111111-2222-3333-4444-555555555555")
        ?? DomainIdentifier.mint()

    static let refreshTokenValue = "fixture-refresh-token-9f2a41cc"
    static let secondRefreshTokenValue = "fixture-refresh-token-rotated-71bd"
    static let accessTokenValue = "fixture-access-token-4d7e6b11"
    static let secondAccessTokenValue = "fixture-access-token-second-8c0a"
    static let codeValue = "fixture-authorization-code-5ab3"

    /// A JWT whose signature is irrelevant here — `AccountIdentity` reads the payload of a
    /// token that came straight back from the token endpoint and verifies nothing.
    static var idToken: String {
        let header = Data(#"{"alg":"RS256","typ":"JWT"}"#.utf8).base64URLEncodedStringNoPadding
        let payload = Data(#"{"sub":"\#(accountID)","email":"\#(email)"}"#.utf8)
            .base64URLEncodedStringNoPadding
        return "\(header).\(payload).c2lnbmF0dXJl"
    }

    static func tokenResponseBody(
        accessToken: String = accessTokenValue,
        refreshToken: String? = refreshTokenValue,
        expiresIn: Int = 3600,
        includeIDToken: Bool = true
    ) -> Data {
        var object: [String: Any] = [
            "access_token": accessToken,
            "expires_in": expiresIn,
            "token_type": "Bearer",
        ]
        if let refreshToken { object["refresh_token"] = refreshToken }
        if includeIDToken { object["id_token"] = idToken }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    static func errorBody(_ code: String) -> Data {
        Data("{\"error\":\"\(code)\"}".utf8)
    }
}

// MARK: - Clock, sleep, jitter

final class FixedClock: DateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ current: Date = Date(timeIntervalSince1970: 1_760_000_000)) {
        self.current = current
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        current = current.addingTimeInterval(interval)
    }
}

final class RecordingSleeper: Sleeping, @unchecked Sendable {
    private let lock = NSLock()
    private var durations: [TimeInterval] = []

    var recorded: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return durations
    }

    func sleep(_ duration: TimeInterval) async throws {
        lock.lock()
        durations.append(duration)
        lock.unlock()
        // Deliberately does not sleep — the delay is asserted, never waited for.
    }
}

/// Records the range each attempt sampled from, which is what A10 asserts. The sample itself
/// is the top of the range so the recorded delay is always inside it and is reproducible.
final class RecordingJitter: JitterSource, @unchecked Sendable {
    private let lock = NSLock()
    private var ranges: [ClosedRange<TimeInterval>] = []
    private let fraction: Double

    init(fraction: Double = 1.0) {
        self.fraction = fraction
    }

    var recordedRanges: [ClosedRange<TimeInterval>] {
        lock.lock()
        defer { lock.unlock() }
        return ranges
    }

    func sample(in range: ClosedRange<TimeInterval>) -> TimeInterval {
        lock.lock()
        ranges.append(range)
        lock.unlock()
        return range.lowerBound + (range.upperBound - range.lowerBound) * fraction
    }
}

// MARK: - Keychain

/// Captures every dictionary that reaches the Security API, which is what makes R11's query
/// and attribute contract assertable without signing or a live Keychain (A6, A7).
final class SpyKeychain: KeychainPerforming, @unchecked Sendable {
    enum Operation {
        case add([String: Any])
        case copyMatching([String: Any])
        case update(query: [String: Any], attributes: [String: Any])
        case delete([String: Any])
    }

    private let lock = NSLock()
    private var operations: [Operation] = []
    private var storage: [String: Data] = [:]

    var recorded: [Operation] {
        lock.lock()
        defer { lock.unlock() }
        return operations
    }

    var copyMatchingCount: Int {
        recorded.filter { if case .copyMatching = $0 { return true } else { return false } }.count
    }

    /// Seeds the backing store directly — the equivalent of an item another process wrote.
    func seed(account: String, data: Data) {
        lock.lock()
        defer { lock.unlock() }
        storage[account] = data
    }

    private func account(in dictionary: [String: Any]) -> String {
        (dictionary[kSecAttrAccount as String] as? String) ?? ""
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.lock()
        operations.append(.add(attributes))
        storage[account(in: attributes)] = attributes[kSecValueData as String] as? Data
        lock.unlock()
        return errSecSuccess
    }

    func copyMatching(_ query: [String: Any], into result: inout CFTypeRef?) -> OSStatus {
        lock.lock()
        operations.append(.copyMatching(query))
        let data = storage[account(in: query)]
        lock.unlock()
        guard let data else { return errSecItemNotFound }
        result = data as CFTypeRef
        return errSecSuccess
    }

    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        lock.lock()
        operations.append(.update(query: query, attributes: attributes))
        let key = account(in: query)
        let exists = storage[key] != nil
        if exists { storage[key] = attributes[kSecValueData as String] as? Data }
        lock.unlock()
        return exists ? errSecSuccess : errSecItemNotFound
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.lock()
        operations.append(.delete(query))
        let key = account(in: query)
        let existed = storage[key] != nil
        storage[key] = nil
        lock.unlock()
        return existed ? errSecSuccess : errSecItemNotFound
    }
}

/// A store whose reads fail with a real OSStatus, for R15.
struct FailingKeychain: KeychainPerforming {
    let status: OSStatus

    func add(_ attributes: [String: Any]) -> OSStatus { status }
    func copyMatching(_ query: [String: Any], into result: inout CFTypeRef?) -> OSStatus { status }
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus { status }
    func delete(_ query: [String: Any]) -> OSStatus { status }
}

// MARK: - Loopback + browser

/// Drives a whole authorization attempt without a socket or a browser: it reads the `state`
/// out of the URL the app opened and redirects it back, optionally mutated (A5).
final class ScriptedAuthorizationFlow: LoopbackListening, BrowserOpening, @unchecked Sendable {
    private let lock = NSLock()
    private let port: UInt16
    private let code: String
    private let mutateState: @Sendable (String) -> String
    private let errorParameter: String?
    private var opened: [URL] = []
    private var continuations: [CheckedContinuation<[URLQueryItem], Error>] = []
    private var pendingItems: [URLQueryItem]?

    init(
        port: UInt16 = 49_222,
        code: String = TokenFixtures.codeValue,
        errorParameter: String? = nil,
        mutateState: @escaping @Sendable (String) -> String = { $0 }
    ) {
        self.port = port
        self.code = code
        self.errorParameter = errorParameter
        self.mutateState = mutateState
    }

    var openedURLs: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return opened
    }

    func start() async throws -> LoopbackSession { ScriptedSession(flow: self, port: port) }

    func open(_ url: URL) {
        lock.lock()
        opened.append(url)
        let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "state" }?.value ?? ""
        var items = [URLQueryItem(name: "state", value: mutateState(state))]
        if let errorParameter {
            items.append(URLQueryItem(name: "error", value: errorParameter))
        } else {
            items.append(URLQueryItem(name: "code", value: code))
        }
        let waiting = continuations
        continuations = []
        if waiting.isEmpty { pendingItems = items }
        lock.unlock()
        for continuation in waiting { continuation.resume(returning: items) }
    }

    fileprivate func awaitRedirect() async throws -> [URLQueryItem] {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let items = pendingItems {
                pendingItems = nil
                lock.unlock()
                continuation.resume(returning: items)
                return
            }
            continuations.append(continuation)
            lock.unlock()
        }
    }
}

private final class ScriptedSession: LoopbackSession, @unchecked Sendable {
    private let flow: ScriptedAuthorizationFlow
    let redirectURI: URL

    init(flow: ScriptedAuthorizationFlow, port: UInt16) {
        self.flow = flow
        self.redirectURI = AuthorizationURLBuilder.redirectURI(port: port)
    }

    func waitForRedirect(timeout: TimeInterval) async throws -> [URLQueryItem] {
        try await flow.awaitRedirect()
    }

    func cancel() {}
}

/// A listener that never receives a redirect, for R8.
struct SilentLoopback: LoopbackListening {
    func start() async throws -> LoopbackSession { SilentSession() }
}

private final class SilentSession: LoopbackSession, @unchecked Sendable {
    let redirectURI = AuthorizationURLBuilder.redirectURI(port: 49_223)
    func waitForRedirect(timeout: TimeInterval) async throws -> [URLQueryItem] {
        throw AuthError.cancelled
    }
    func cancel() {}
}

// MARK: - Shared helpers

enum TestSupport {
    static func config(
        clientID: String = "1234567890-testclient.apps.googleusercontent.com",
        refreshSkew: TimeInterval = 300,
        maxRefreshAttempts: Int = 8
    ) -> OAuthClientConfig {
        OAuthClientConfig(
            clientID: clientID,
            maxRefreshAttempts: maxRefreshAttempts,
            keychainAccessGroup: "TEAMID.group.scrim.fledgeling.app"
        )
    }

    /// A real cross-process lock rooted in a fresh temp directory, so nothing here depends on
    /// an App Group container that only exists in a signed build.
    static func temporaryLock() throws -> (lock: FileRefreshLock, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("scrim-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (FileRefreshLock(containerURL: directory), directory)
    }

    static func credential(
        expiresIn: TimeInterval?,
        now: Date,
        refreshToken: String = TokenFixtures.refreshTokenValue,
        accessToken: String? = TokenFixtures.accessTokenValue
    ) -> StoredCredential {
        StoredCredential(
            accountID: TokenFixtures.accountID,
            refreshToken: RefreshToken(refreshToken),
            accessToken: accessToken.map(AccessToken.init),
            accessTokenExpiry: expiresIn.map { now.addingTimeInterval($0) }
        )
    }
}
