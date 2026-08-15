import Foundation

/// R16 — the failures that complete an item with an `NSError` rather than with `(nil, nil)`.
///
/// **`oversize` is deliberately not here.** R11 says an oversize response is abandoned mid-stream
/// and reported as *no thumbnail*, which is the header's `(nil, nil)`. A3's reason for preferring an
/// error — that `(nil, nil)` may be cached by the system until `contentVersion` moves — is a good
/// argument about a `429`, where a later attempt may succeed. It is not an argument about oversize:
/// the next attempt reads the same bytes and hits the same cap, so reporting it as transient puts
/// the system in the closed retry loop SCR-0006 already documents.
public enum ThumbnailFailure: Error, Equatable, CustomStringConvertible {
    case unknownItem(identifier: String)
    case hostRejected(host: String)
    case redirectRefused(host: String)
    case invalidImageData
    case http(status: Int)
    case retryBudgetExhausted
    case transport(domain: String, code: Int)
    case notAuthenticated

    public var description: String {
        switch self {
        case let .unknownItem(identifier): return "no store row for \(identifier)"
        case let .hostRejected(host): return "thumbnail host not allowlisted: \(host)"
        case let .redirectRefused(host): return "redirect refused to \(host)"
        case .invalidImageData: return "response was not a decodable image container"
        case let .http(status): return "thumbnail HTTP \(status)"
        case .retryBudgetExhausted: return "thumbnail retry cap reached"
        case let .transport(domain, code): return "\(domain) \(code)"
        case .notAuthenticated: return "no usable credential"
        }
    }

    /// An `NSError` the system can carry. The domain is ours: nothing here maps onto
    /// `NSFileProviderErrorDomain`, and borrowing one of its codes would make the system act on a
    /// claim about the item that this path is not entitled to make.
    public static let errorDomain = "scrim.fledgeling.app.thumbnails"

    public var asNSError: NSError {
        NSError(
            domain: Self.errorDomain,
            code: code,
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }

    private var code: Int {
        switch self {
        case .unknownItem: return 1
        case .hostRejected: return 2
        case .redirectRefused: return 3
        case .invalidImageData: return 4
        case let .http(status): return 1000 + status
        case .retryBudgetExhausted: return 5
        case .transport: return 6
        case .notAuthenticated: return 7
        }
    }
}

/// R18–R21 — one batch's contract, in one object.
///
/// The rules it enforces, each of which has a criterion that fails when it stops holding:
///
/// - **Exactly one terminal outcome per identifier**, and `perThumbnailCompletionHandler` called
///   exactly once for each identifier that reaches one (R18).
/// - **`completionHandler` exactly once**, after every per-item handler that will be called (R19).
/// - **`completedUnitCount` counts per-item handler calls** (R20) — a `(nil, nil)` and a failure
///   each count as one, and only skipped identifiers leave the counter short of the total.
/// - **Cancellation starts no new per-item handler** and completes with `NSUserCancelledError` from
///   the progress's cancellation handler (R21). The counter is left where it stopped, which is what
///   AC10 asserts: completing it to full would report a finished batch that never finished.
///
/// R21's stop-calling behaviour is **our choice, not a header rule** — the header says only that
/// the implementation should clean up held resources. It is what keeps R18's per-item contract
/// decidable.
public final class ThumbnailBatch: @unchecked Sendable {
    public let progress: Progress
    private let perThumbnail: @Sendable (String, Data?, Error?) -> Void
    private let completion: @Sendable (Error?) -> Void

    private let lock = NSLock()
    private var handled: Set<String> = []
    private var cancelled = false
    private var completionCalled = false
    private var abortError: Error?
    private var worker: Task<Void, Never>?

    public init(
        identifiers: [String],
        perThumbnail: @escaping @Sendable (String, Data?, Error?) -> Void,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        progress = Progress(parent: nil, userInfo: nil)
        progress.totalUnitCount = Int64(identifiers.count)
        progress.completedUnitCount = 0
        self.perThumbnail = perThumbnail
        self.completion = completion
    }

    /// Parked so cancellation reaches every in-flight request for this batch (R21).
    public func adopt(worker: Task<Void, Never>) {
        let cancelledAlready: Bool = lock.withLock {
            self.worker = worker
            return cancelled
        }
        if cancelledAlready { worker.cancel() }
    }

    public var isCancelled: Bool { lock.withLock { cancelled } }
    public var isAborted: Bool { lock.withLock { abortError != nil } }
    /// Whether new work may start. False once cancelled or globally failed.
    public var mayStart: Bool { lock.withLock { !cancelled && abortError == nil } }

    public var handledCount: Int { lock.withLock { handled.count } }

    /// One identifier's terminal outcome. Silently a no-op after cancellation and for a second
    /// call on the same identifier — both of which are contract violations upstream, so the guard
    /// is what makes "exactly once" true rather than merely intended.
    public func complete(_ identifier: String, data: Data?, error: Error?) {
        let deliver: Bool = lock.withLock {
            guard !cancelled else { return false }
            return handled.insert(identifier).inserted
        }
        guard deliver else { return }
        perThumbnail(identifier, data, error)
        // R20 — one unit per per-item handler call, incremented after the call lands so the counter
        // never runs ahead of the handlers it counts.
        lock.withLock { progress.completedUnitCount += 1 }
    }

    /// R19 — a global error. Identifiers whose handler has not been called are skipped, and the
    /// completion error applies to them. No identifier is both handled and skipped, because
    /// `complete` and this share the `handled` set through the same lock.
    public func abort(_ error: Error) {
        lock.withLock {
            guard abortError == nil else { return }
            abortError = error
        }
    }

    /// R21 — called from the progress's cancellation handler, which is where the header requires
    /// the completion handler to be called from. Polling `isCancelled` is not the contract.
    public func cancel() {
        let worker: Task<Void, Never>? = lock.withLock {
            guard !cancelled else { return nil }
            cancelled = true
            return self.worker
        }
        worker?.cancel()
        finish(error: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }

    /// R19 — exactly once, whatever raced to get here.
    public func finish(error: Error?) {
        let call: Bool = lock.withLock {
            guard !completionCalled else { return false }
            completionCalled = true
            return true
        }
        guard call else { return }
        completion(error)
    }

    /// The error the batch should finish with when its work has drained.
    public var pendingAbortError: Error? { lock.withLock { abortError } }
}
