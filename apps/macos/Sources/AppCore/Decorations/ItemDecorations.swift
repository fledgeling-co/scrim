#if canImport(FileProvider)
    import FileProvider
    import Foundation

    /// Clause 1 — the conformance, on the **item**.
    ///
    /// `NSFileProviderItemDecorating` refines `NSFileProviderItem`, so `decorations` belongs to the
    /// thing being described and not to the extension class. An earlier reading put it on
    /// `NSFileProviderReplicatedExtension`, where there is nothing for it to describe.
    ///
    /// It lives here rather than in `Sources/FileProviderExtension/` — a divergence from the plan,
    /// and for the reason the plan itself cares about: `EnumeratedItem` is an AppCore type, so a
    /// conformance declared in the extension target would be retroactive, warned about under Swift
    /// 6, and invisible to the enumerators in AppCore that emit the item. The rest of
    /// `Decorations/` stays free of FileProvider; this one file is the bridge, and it is the only
    /// thing in it.
    ///
    /// No `@available` gate: `NSFileProviderItemDecoration.h` marks both the identifier typedef
    /// and the protocol `FILEPROVIDER_API_AVAILABILITY_V3_IOS`, which expands to
    /// `API_AVAILABLE(macos(11.0), ios(16.0))` — below this project's 14.0 deployment target
    /// (Q5, confirmed against the shipping SDK).
    extension EnumeratedItem: NSFileProviderItemDecorating {
        /// At most one `Badge`, optionally accompanied by the `Sharing` identifier. The array is
        /// resolved before the item is built, because macOS displays only the first decoration in
        /// each category and a longer array would be the system choosing for us.
        ///
        /// Nil rather than `[]` when there is nothing to draw: the property is declared nullable
        /// and an empty array is a claim where no claim is needed.
        public var decorations: [NSFileProviderItemDecorationIdentifier]? {
            guard !decorationIdentifiers.isEmpty else { return nil }
            return decorationIdentifiers.map(NSFileProviderItemDecorationIdentifier.init(rawValue:))
        }
    }
#endif
