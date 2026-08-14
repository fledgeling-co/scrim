import AppCore
import FileProvider
import Foundation

/// R8's one framework call: where the system put a domain's replica on disk.
///
/// It is here rather than in `FileProviderDomainManager` because it is a *host* concern —
/// "Open in Finder" is a menu-bar action — and because `DomainManaging` is the seam every
/// SCR-0004 acceptance criterion is written against. Adding a member to that protocol for one
/// host affordance would make every existing double implement it to keep compiling.
public enum FinderLocation {
    /// `getUserVisibleURL(for:)` returns a security-scoped URL for the domain's root container.
    /// Constructing the path instead would be a guess about a location Apple documents nowhere
    /// and moves between releases.
    public static func userVisibleURL(for identifier: DomainIdentifier) async throws -> URL {
        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: identifier.rawValue),
            displayName: ""
        )
        guard let manager = NSFileProviderManager(for: domain) else {
            throw NSError(
                domain: NSFileProviderErrorDomain,
                code: NSFileProviderError.providerNotFound.rawValue
            )
        }
        return try await manager.getUserVisibleURL(for: .rootContainer)
    }
}
