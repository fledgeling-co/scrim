import Foundation

/// AC13b — whether this host can serve `NSFileProviderSearching`, as a value.
///
/// The protocol, the domain flag and every search type are `API_AVAILABLE(macos(26.0))` and
/// unavailable on every other platform (`NSFileProviderDefines.h`'s
/// `FILEPROVIDER_API_AVAILABILITY_SEARCH`). That means the extension's conformance sits behind an
/// `@available(macOS 26.0, *)` guard, and anything decided *inside* that guard is unreachable from
/// `swift test` on a host below 26 — the branch would be untestable exactly where it matters.
///
/// So the decision is taken here, over a version passed in, and the guard in the shipping code has
/// one branch and nothing behind it. `isAvailableOnThisHost` is the same predicate applied to the
/// running system, which is what a call site uses.
public enum SearchAvailability {
    /// `FILEPROVIDER_API_AVAILABILITY_SEARCH` is `API_AVAILABLE(macos(26.0))`. macOS 26 is Tahoe;
    /// the research corpus called the same release "macOS 16", which is where the whole feature's
    /// version confusion started.
    public static let minimumMajorVersion = 26

    public static func isAvailable(hostVersion: OperatingSystemVersion) -> Bool {
        hostVersion.majorVersion >= minimumMajorVersion
    }

    /// The predicate applied to the running system.
    ///
    /// `isOperatingSystemAtLeast` rather than the raw version numbers: on a host reporting a
    /// compatibility-mode version (an app built against an older SDK sees a capped
    /// `operatingSystemVersion`), the raw comparison and the system's own answer can disagree, and
    /// the system's is the one the `@available` check will use.
    public static var isAvailableOnThisHost: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: minimumMajorVersion, minorVersion: 0, patchVersion: 0)
        )
    }
}
