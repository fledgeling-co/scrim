import Foundation

/// Clauses 1 and 4 as one total function — **the only place a `vnd.google-apps.*` string is
/// interpreted**.
///
/// Every other file in this feature branches on the answer, and it is the one decision here that
/// is irreversible in the user's Finder: an item classified wrong gets the wrong extension, the
/// wrong Kind, and either a stub where bytes belong or a download attempt on a thing that has no
/// bytes at all.
///
/// The two exclusions carry the same weight as the inclusions. A folder stays a folder, and a
/// `vnd.google-apps.shortcut` is not Workspace-native — it is `ShortcutResolver`'s, and resolving
/// one can land on a binary blob that fetches normally.
public enum WorkspaceKind: String, Sendable, Equatable, CaseIterable {
    case document
    case spreadsheet
    case presentation
    case drawing
    /// Clause 4's catch-all: script, form, site, map, jam, video, and anything Google ships next.
    /// There is deliberately **no** per-type case beyond the four with their own extension —
    /// a new `vnd.google-apps.*` type must land somewhere sane without a code change.
    case other

    /// Nil for a folder, a shortcut, and every binary MIME type.
    public static func kind(forMimeType mimeType: String) -> WorkspaceKind? {
        guard mimeType.hasPrefix(DriveMimeType.workspacePrefix) else { return nil }
        guard mimeType != DriveMimeType.folder, mimeType != DriveMimeType.shortcut else {
            return nil
        }
        switch mimeType {
        case "application/vnd.google-apps.document": return .document
        case "application/vnd.google-apps.spreadsheet": return .spreadsheet
        case "application/vnd.google-apps.presentation": return .presentation
        case "application/vnd.google-apps.drawing": return .drawing
        default: return .other
        }
    }

    /// Clause 4. **Scrim's own mapping** — it does not attempt to reproduce Google Drive for
    /// desktop's full extension set, which the corpus does not document (Open question 6).
    public var fileExtension: String {
        switch self {
        case .document: return "gdoc"
        case .spreadsheet: return "gsheet"
        case .presentation: return "gslides"
        case .drawing: return "gdraw"
        case .other: return "glink"
        }
    }

    /// The Finder Kind column string, from `finder-workspace-doc.html`. Rendered by the UTI
    /// declaration in `Info-App.plist`, not by us — this constant is what that declaration and
    /// the copy lint are both checked against, so a reword is a diff in one place.
    public var kindDescription: String {
        switch self {
        case .document: return "Google Doc"
        case .spreadsheet: return "Google Sheet"
        case .presentation: return "Google Slides"
        case .drawing: return "Google Drawing"
        case .other: return "Google Drive Link"
        }
    }

    /// The identifier the **imported** type declaration carries (clause 5).
    ///
    /// Google's own identifiers for the `.gdoc` family are not established anywhere in the corpus
    /// (Open question 6), so this is Scrim's best knowledge of a type it does not own rather than
    /// a verified quotation. Declaring it *imported* is what makes that safe: where Google Drive
    /// for desktop is installed it exports its own declaration, LaunchServices prefers the
    /// exporter, and the user's existing association wins (clause 5, Q7). Nothing here requests a
    /// handler ordering.
    public var typeIdentifier: String {
        switch self {
        case .document: return "com.google.drive.document"
        case .spreadsheet: return "com.google.drive.spreadsheet"
        case .presentation: return "com.google.drive.presentation"
        case .drawing: return "com.google.drive.drawing"
        case .other: return "com.google.drive.link"
        }
    }

    /// The filename a Workspace item is enumerated under. Clause 7 hides the extension in Finder;
    /// it is still on the name, because the UTI is resolved from it.
    ///
    /// An item whose Drive name already ends in the right extension is left alone rather than
    /// given a second one — Drive permits a document literally named `Plan.gdoc`.
    public func filename(forDriveName name: String) -> String {
        let suffix = ".\(fileExtension)"
        if name.lowercased().hasSuffix(suffix) { return name }
        return name + suffix
    }
}
