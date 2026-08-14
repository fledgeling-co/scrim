import CryptoKit
import Foundation

/// Clause 10's `contentVersion` and clause 11's `metadataVersion`, for a Workspace-native item.
///
/// **Fixed width is a hard requirement, not a style choice.** `NSFileProviderItemVersion` states
/// that "components are limited to 128 bytes in size" and documents no recovery behaviour past
/// that, and a `webViewLink` carrying a resource key is frequently past 128 bytes of UTF-8 on its
/// own. So the version is never the stub and never the raw link: it is a SHA-256, which is 32
/// bytes whatever it is taken over.
///
/// **`thumbnailVersion` is in the content digest and `modifiedTime` is not.** The exclusion is
/// what the clause was written for — both `modifiedTime` and Drive `version` move on every
/// server-side change, so including either would invalidate every local stub on every edit and
/// re-fetch a file whose bytes cannot change. The *inclusion* was added after SCR-0012's review:
/// the system's thumbnail cache invalidates on `contentVersion` alone, so without it macOS would
/// hold the first preview of every Google Doc forever, even while our own cache held the correct
/// new bytes. Including it moves `contentVersion` exactly when the preview goes stale — and the
/// `fetchContents` that follows is clause 9: the local stub, no network, no progress pie.
public enum WorkspaceItemVersion {
    /// Clause 10 — over the exact stub bytes, plus `thumbnailVersion`.
    ///
    /// The stub bytes rather than the fields they were built from, deliberately: they are what is
    /// on disk, so a change to the stub's *shape* — a key added, a key renamed — moves the version
    /// and restages every stub, which is exactly what should happen and what a field-wise digest
    /// would silently miss.
    public static func contentVersion(stub: Data, thumbnailVersion: String?) -> Data {
        var input = Data()
        append(&input, Data("workspace-stub".utf8))
        append(&input, stub)
        append(&input, Data((thumbnailVersion ?? "").utf8))
        return Data(SHA256.hash(data: input))
    }

    /// Clause 10, from a row's fields. Rebuilds the stub rather than taking a second derivation:
    /// two functions that both claim to know the bytes are two functions that drift.
    public static func contentVersion(
        fileId: String,
        webViewLink: String?,
        thumbnailVersion: String?
    ) -> Data {
        let stub = WorkspaceStub.bytes(forFileId: fileId, webViewLink: webViewLink) ?? Data()
        return contentVersion(stub: stub, thumbnailVersion: thumbnailVersion)
    }

    // Clause 11 — `metadataVersion` for a Workspace-native item is Drive `version` plus
    // `modifiedTime`. **There is no separate function for it, and that is the implementation.**
    // SCR-0005's `ItemMapping.metadataVersion(for:)` already derives from `version + name +
    // parents + trashed` plus the capability subset, and clause 11's two inputs are a strict
    // subset of those — so the clause holds on every Workspace item without a second derivation.
    // Narrowing it for Workspace items would be a regression rather than a clarification: a
    // renamed or moved Doc would stop moving its `metadataVersion`, and the new name would never
    // reach Finder.

    /// A length-prefixed append, so no combination of components can produce another
    /// combination's digest — `["a", "bc"]` and `["ab", "c"]` must not collide.
    private static func append(_ input: inout Data, _ component: Data) {
        var length = UInt32(component.count).bigEndian
        withUnsafeBytes(of: &length) { input.append(contentsOf: $0) }
        input.append(component)
    }
}
