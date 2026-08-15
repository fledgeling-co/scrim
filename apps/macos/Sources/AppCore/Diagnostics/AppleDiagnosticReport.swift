import FileProvider
import Foundation

/// R10–R12 — "Also send a report to Apple", the secondary action.
///
/// **It is secondary in the strong sense**: it cannot fail the bundle, cannot change a byte of it,
/// and cannot raise an alert. The header is unusually plain about what the call is
/// (`NSFileProviderManager.h:635-663`) — it asks the *user* for permission, sends to **Apple**,
/// returns nothing to us, is globally throttled "preventing spamming the users", and "will return
/// whether the call was allowed or not - not if it suceed". So a non-error completion means macOS
/// accepted the request. It does not mean a report was sent, and R11 forbids saying that it does.
public protocol AppleDiagnosticReporting: Sendable {
    func requestDiagnosticCollection(
        for identifier: DomainIdentifier,
        itemIdentifier: String?,
        symptom: String
    ) async throws
}

/// R10 — availability, as one answer rather than an `#available` at each call site.
///
/// A7 keeps the target floor at macOS 14, so this is a runtime question on every build. The
/// control is absent below 15.4 rather than disabled: a disabled control invites the user to
/// wonder what they are missing, and on macOS 14 there is nothing to miss.
public enum AppleDiagnosticReportAvailability {
    public static var isSupported: Bool {
        if #available(macOS 15.4, *) { return true }
        return false
    }

    /// The version the availability macro `FILEPROVIDER_API_AVAILABILITY_FEEDBACK` resolves to.
    public static let minimumOSVersion = "15.4"
}

/// What happened, in the only three shapes R11 permits us to describe.
public enum AppleDiagnosticReportOutcome: Sendable, Equatable {
    /// R11 — "macOS accepted the request", never "a report was sent".
    case accepted
    /// macOS declined, threw, or throttled. Recorded, never alerted (R12).
    case notAccepted(reason: String)
    /// Below macOS 15.4. The control was not offered, so this is not reachable from the UI.
    case unsupported
}

/// R12 — runs the request and cannot do anything else.
///
/// The only exit is an outcome value. There is no throwing path out of this type, which is what
/// makes "a failure, throttle or decline leaves the saved bundle unaffected and raises no error
/// alert" a property of the code rather than of every caller remembering to `try?`.
public struct AppleDiagnosticReportRequest: Sendable {
    private let reporter: AppleDiagnosticReporting
    private let isSupported: Bool

    public init(
        reporter: AppleDiagnosticReporting,
        isSupported: Bool = AppleDiagnosticReportAvailability.isSupported
    ) {
        self.reporter = reporter
        self.isSupported = isSupported
    }

    public func send(
        for identifier: DomainIdentifier,
        itemIdentifier: String?,
        symptom: String
    ) async -> AppleDiagnosticReportOutcome {
        guard isSupported else { return .unsupported }
        do {
            try await reporter.requestDiagnosticCollection(
                for: identifier,
                itemIdentifier: itemIdentifier,
                symptom: symptom
            )
            return .accepted
        } catch {
            return .notAccepted(reason: String(describing: error))
        }
    }
}

/// The real implementation. Availability-gated rather than guarded by the target floor (A7).
public struct FileProviderAppleDiagnosticReporter: AppleDiagnosticReporting {
    public init() {}

    public func requestDiagnosticCollection(
        for identifier: DomainIdentifier,
        itemIdentifier: String?,
        symptom: String
    ) async throws {
        guard #available(macOS 15.4, *) else { return }
        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: identifier.rawValue),
            displayName: identifier.rawValue
        )
        guard let manager = NSFileProviderManager(for: domain) else { return }
        // R10 — the reported item's identifier, or the root container when there is none.
        let item =
            itemIdentifier.map(NSFileProviderItemIdentifier.init(_:)) ?? .rootContainer
        try await manager.requestDiagnosticCollection(
            for: item,
            errorReason: NSError(
                domain: "scrim.fledgeling.app.diagnostics",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: symptom]
            )
        )
    }
}
