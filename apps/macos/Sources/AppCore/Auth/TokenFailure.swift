import Foundation

/// Spec R20 — token-endpoint failures classify into exactly two classes, and anything
/// unrecognised is transient. Getting this backwards signs a user out on a flaky network.
public enum TokenFailureClassifier {
    /// The closed terminal set, and only on 400/401.
    public static func classify(status: Int, body: Data) -> AuthError {
        if status >= 200, status < 300 { return .transient(.unrecognised(status: status, code: nil)) }

        let code = errorCode(in: body)
        if status == 400 || status == 401,
            let code,
            let terminal = TerminalTokenError(rawValue: code) {
            return .terminal(terminal)
        }
        if status == 429 { return .transient(.rateLimited) }
        if status >= 500, status < 600 { return .transient(.serverError(status)) }
        return .transient(.unrecognised(status: status, code: code))
    }

    /// A transport failure never reaches a status code, and never means "signed out".
    public static func classify(transportError: Error) -> AuthError {
        if let authError = transportError as? AuthError { return authError }
        if let urlError = transportError as? URLError {
            switch urlError.code {
            case .timedOut: return .transient(.timeout)
            default: return .transient(.network)
            }
        }
        return .transient(.network)
    }

    /// The OAuth error response is `{"error": "...", "error_description": "..."}`. Only the
    /// `error` code is read — `error_description` is a server-supplied string that has no
    /// place in a classification decision or a log line.
    static func errorCode(in body: Data) -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let code = object["error"] as? String
        else { return nil }
        return code
    }
}
