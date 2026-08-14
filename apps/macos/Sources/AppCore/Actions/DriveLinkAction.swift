#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// Resolving an item to its Drive page, for Copy Drive Link and Open in Google Drive.
    ///
    /// One implementation shared by both, so the absent-field rule has exactly one behaviour. R9:
    /// where `webViewLink` is absent for an item the action fails with an error naming it, and it
    /// **never** falls back to a synthesised `https://drive.google.com/…` URL built from the
    /// `fileId`. A synthesised link is right often enough to be trusted and wrong on shared
    /// drives, shortcuts and link-shared files, which is the worst combination available.
    ///
    /// The link comes from the store row (R9), never from a `files.get`: R20 forbids holding the
    /// completion handler open across network I/O, and materialising the item to read it would be
    /// the opposite of the point.
    public enum DriveLinkAction {
        public enum Failure: Error, Equatable, CustomStringConvertible {
            /// An identifier this product did not mint.
            case unrecognisedIdentifier(String)
            /// No row — the item is not one we enumerated into this domain.
            case noSuchItem(fileId: String)
            /// The row exists and carries no `webViewLink`. Named, because the user needs to know
            /// *which* of a multi-item selection could not be copied.
            case noStoredLink(itemName: String)
            /// The stored value is not a URL. Refusing is the same rule as refusing to synthesise.
            case malformedLink(itemName: String)

            public var description: String {
                switch self {
                case let .unrecognisedIdentifier(raw):
                    return "“\(raw)” is not a Scrim item."
                case let .noSuchItem(fileId):
                    return "Scrim has no record of the item \(fileId)."
                case let .noStoredLink(name):
                    return "Scrim has no Drive link stored for “\(name)” yet."
                case let .malformedLink(name):
                    return "The Drive link stored for “\(name)” is not a usable address."
                }
            }
        }

        public struct Resolved: Equatable, Sendable {
            public let url: URL
            public let itemName: String
        }

        /// The first item in the selection that resolves, or the failure from the first item.
        ///
        /// A multi-item selection copies one link, because the pasteboard holds one string and a
        /// newline-joined list of URLs is not something any receiving app treats as a link.
        public static func resolve(
            _ identifiers: [NSFileProviderItemIdentifier],
            domainId: String,
            in store: StoreReading
        ) -> Result<Resolved, Failure> {
            guard let first = identifiers.first else {
                return .failure(.unrecognisedIdentifier(""))
            }
            return resolve(first, domainId: domainId, in: store)
        }

        public static func resolve(
            _ identifier: NSFileProviderItemIdentifier,
            domainId: String,
            in store: StoreReading
        ) -> Result<Resolved, Failure> {
            guard let parsed = DriveItemIdentifier(rawValue: identifier.rawValue) else {
                return .failure(.unrecognisedIdentifier(identifier.rawValue))
            }
            let row: Item?
            do {
                row = try store.item(domainId: domainId, fileId: parsed.fileId)
            } catch {
                return .failure(.noSuchItem(fileId: parsed.fileId))
            }
            guard let row else { return .failure(.noSuchItem(fileId: parsed.fileId)) }
            guard let link = row.webViewLink, !link.isEmpty else {
                return .failure(.noStoredLink(itemName: row.name))
            }
            guard let url = URL(string: link), url.scheme != nil else {
                return .failure(.malformedLink(itemName: row.name))
            }
            return .success(Resolved(url: url, itemName: row.name))
        }
    }
#endif
