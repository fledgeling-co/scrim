#if canImport(FileProvider)
    import FileProvider
    import Foundation

    /// The two ways a FileProviderUI request can end (R23), behind a seam so the count is
    /// assertable off-device.
    ///
    /// `FPUIActionExtensionContext` declares exactly these two methods, so the extension conforms
    /// the real context to this protocol without an adapter object.
    public protocol ActionRequestTerminating: AnyObject {
        func completeRequest()
        func cancelRequest(withError error: Error)
    }

    /// The domain and code `cancelRequest(withError:)` must carry.
    ///
    /// Spelled here rather than imported from `FileProviderUI` so `AppCore` — which the gate
    /// compiles and the tests drive — does not have to link a view-service framework to state
    /// what a cancellation looks like. The values are `FPUIErrorDomain` and
    /// `FPUIExtensionErrorCodeUserCancelled`, and `ActionViewControllerTests` in the UI target
    /// checks them against the real symbols.
    public enum ActionRequestError {
        public static let domain = "FPUIErrorDomain"
        /// `FPUIExtensionErrorCodeUserCancelled` — the first case of the enum, so zero.
        public static let userCancelledCode = 0

        public static let userCancelled = NSError(
            domain: domain,
            code: userCancelledCode,
            userInfo: [NSLocalizedDescriptionKey: "You stopped this action."]
        )
    }

    /// Counts terminations instead of making them — AC14's spy.
    public final class RecordingRequestTerminator: ActionRequestTerminating, @unchecked Sendable {
        public enum Termination: Equatable {
            case completed
            case cancelled(domain: String, code: Int)
        }

        private let lock = NSLock()
        private var recorded: [Termination] = []

        public init() {}

        public func completeRequest() {
            lock.lock()
            defer { lock.unlock() }
            recorded.append(.completed)
        }

        public func cancelRequest(withError error: Error) {
            let nsError = error as NSError
            lock.lock()
            defer { lock.unlock() }
            recorded.append(.cancelled(domain: nsError.domain, code: nsError.code))
        }

        public var terminations: [Termination] {
            lock.lock()
            defer { lock.unlock() }
            return recorded
        }
    }
#endif
