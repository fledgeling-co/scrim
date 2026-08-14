import Foundation
import SyncStore

#if canImport(FileProvider)
    import FileProvider
#endif

/// The one place an OS failure becomes a user-facing word (clause 4, clause 5, clause 6, R6).
///
/// **Three properties of the shipping header shape this, and a plausible reading gets each
/// wrong.**
///
/// 1. A directory failure names its offenders **by URL, not by item identifier**.
///    `NSFileProviderError.h` on `NonEvictableChildren`: *"-[NSError underlyingErrors] is set to
///    an array of the underlying errors. Each one has `NSURLErrorKey` set to identify the
///    particular file or directory affected by this error."* So unwrapping needs a translation
///    step through `getIdentifierForUserVisibleFileAtURL:`, and R6's fallback lives *there* — a
///    URL that will not translate still yields a blocker, named by its last path component,
///    because `EvictionBlocker.displayName` is non-optional and a view has nothing to fall back
///    to.
/// 2. That list is *"capped to an implementation-defined number"* (same header). One unwrap is a
///    **sample** of the offenders, never the set of them, which is why the engine re-drives
///    (clause 7) rather than treating a single error as the complete blocker list.
/// 3. `nonEvictableChildren` never becomes a `reason`. It is not an `EvictionReason` case at all,
///    so clause 4's ban is structural.
public enum EvictionErrorMapper {
    /// The framework codes, spelled out rather than referenced, so the taxonomy is legible next to
    /// clause 5's table. Their values are asserted against the framework's own symbols in
    /// `EvictionErrorMapperTests` — the header is the documentation, the compiler is the authority.
    public enum Code {
        public static let nonEvictableChildren = -2006
        public static let unsyncedEdits = -2007
        public static let nonEvictable = -2008
        /// `NSFileWriteNoPermissionError`.
        public static let writeNoPermission = 513
        /// `EBUSY`.
        public static let busy = 16
        /// `EMLINK`.
        public static let tooManyLinks = 31
    }

    public static let fileProviderDomain = "NSFileProviderErrorDomain"
    public static let posixDomain = NSPOSIXErrorDomain
    public static let cocoaDomain = NSCocoaErrorDomain

    /// Clause 5's table, as a total function. Every input maps; nothing is dropped.
    public static func reason(for error: NSError) -> EvictionReason {
        switch (error.domain, error.code) {
        case (fileProviderDomain, Code.unsyncedEdits): return .notUploaded
        case (cocoaDomain, Code.writeNoPermission): return .localChanges
        case (fileProviderDomain, Code.nonEvictable): return .keptOffline
        case (posixDomain, Code.busy): return .openElsewhere
        case (posixDomain, Code.tooManyLinks): return .hardLinked
        default: return .unknown
        }
    }

    /// What a caller supplies so a URL can become a named blocker.
    ///
    /// Both steps can fail and both failures are survivable: an unresolvable URL keeps its last
    /// path component as the name, and an identifier with no row in our store does the same
    /// (R6). Neither produces a blocker whose name is a raw `gdrive:` identifier, which is the
    /// string a user must never be shown.
    public struct Naming {
        /// `getIdentifierForUserVisibleFileAtURL:`, already unwrapped to a Drive `fileId`.
        public var fileId: (URL) -> String?
        /// The item's Finder display name from our own catalogue.
        public var displayName: (String) -> String?

        public init(
            fileId: @escaping (URL) -> String?,
            displayName: @escaping (String) -> String?
        ) {
            self.fileId = fileId
            self.displayName = displayName
        }
    }

    /// One failed eviction call, as blockers.
    ///
    /// - `target` is the item the call was issued against, and its display name, for the two cases
    ///   where the error names nobody: a direct per-item failure, and the empty-`underlyingErrors`
    ///   directory failure (Q3), which yields **one** `unknown` blocker on the directory rather
    ///   than zero. A run that reported a failure and no blockers would be a report that says
    ///   nothing was in the way.
    public static func blockers(
        from error: Error,
        target: String,
        targetDisplayName: String,
        naming: Naming
    ) -> [EvictionBlocker] {
        let nsError = error as NSError
        guard nsError.domain == fileProviderDomain,
            nsError.code == Code.nonEvictableChildren
        else {
            return [
                EvictionBlocker(
                    itemIdentifier: target,
                    displayName: targetDisplayName,
                    reason: reason(for: nsError),
                    rawErrorDomain: nsError.domain,
                    rawErrorCode: nsError.code
                )
            ]
        }

        let underlying = underlyingErrors(of: nsError)
        guard !underlying.isEmpty else {
            // Q3 — the directory said "a child stopped me" and named none. The honest report is
            // one unrecognised blocker on the directory, carrying the raw code, never silence.
            return [
                EvictionBlocker(
                    itemIdentifier: target,
                    displayName: targetDisplayName,
                    reason: .unknown,
                    rawErrorDomain: nsError.domain,
                    rawErrorCode: nsError.code
                )
            ]
        }

        var blockers: [EvictionBlocker] = []
        var seen: Set<String> = []
        for child in underlying {
            let blocker = blocker(fromUnderlying: child, naming: naming)
            guard seen.insert(blocker.itemIdentifier).inserted else { continue }
            blockers.append(blocker)
        }
        return blockers
    }

    /// `underlyingErrors` where the runtime provides it, falling back to the single
    /// `NSUnderlyingErrorKey` where an error carries only one.
    ///
    /// Both are read because the two are not the same key: `underlyingErrors` is the plural
    /// accessor the header names for this error, and a userInfo carrying only the singular key
    /// would otherwise unwrap to nothing and be reported as an unnamed directory blocker.
    static func underlyingErrors(of error: NSError) -> [NSError] {
        var collected = error.underlyingErrors.map { $0 as NSError }
        if collected.isEmpty, let single = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            collected = [single]
        }
        return collected
    }

    static func blocker(fromUnderlying child: NSError, naming: Naming) -> EvictionBlocker {
        let url = child.userInfo[NSURLErrorKey] as? URL
        let reason = reason(for: child)
        guard let url else {
            // The header says every underlying error carries the key. When one does not, the
            // offender is unnameable and the raw code is all there is — reported as such rather
            // than dropped, because a dropped blocker is an item the report says nothing about.
            return EvictionBlocker(
                itemIdentifier: unnamedOffenderIdentifier(child),
                displayName: unnamedOffenderName,
                reason: reason,
                rawErrorDomain: child.domain,
                rawErrorCode: child.code
            )
        }
        // R6 — the fallback is resolved here, at the translation, not in a view.
        let fallbackName = url.lastPathComponent.isEmpty
            ? unnamedOffenderName : url.lastPathComponent
        guard let fileId = naming.fileId(url) else {
            return EvictionBlocker(
                itemIdentifier: url.path,
                displayName: fallbackName,
                reason: reason,
                rawErrorDomain: child.domain,
                rawErrorCode: child.code
            )
        }
        return EvictionBlocker(
            itemIdentifier: fileId,
            displayName: naming.displayName(fileId) ?? fallbackName,
            reason: reason,
            rawErrorDomain: child.domain,
            rawErrorCode: child.code
        )
    }

    /// Distinct per raw code so two unnameable offenders of different kinds are not deduplicated
    /// into one, and stable so the same one arriving on two passes is.
    static func unnamedOffenderIdentifier(_ error: NSError) -> String {
        "unnamed:\(error.domain):\(error.code)"
    }

    /// The sentinel a blocker carries when the offender could not be named at all.
    ///
    /// A String Catalog **key**, not English: this module holds no user-facing text, and the row
    /// renderer resolves it through the same catalog every other string goes through. What R6
    /// asks for is that the *decision* — this URL will not name an item — is taken here at the
    /// translation rather than left to a view to notice, and it is: a view is handed a key it
    /// looks up, never a raw `gdrive:` identifier to display.
    public static let unnamedOffenderName = "eviction.blocker.unnamed"
}
