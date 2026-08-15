import Foundation

/// One export target Drive reports for a MIME type, as the sheet lists it.
public struct ExportTarget: Sendable, Equatable {
    /// The export MIME type sent to `files.export` as `mimeType=`.
    public let mimeType: String
    /// The extension the written file carries.
    public let fileExtension: String
    /// The sheet's label for it — "Word (.docx)", from `finder-workspace-doc.html`.
    public let label: String
    /// Clause 17's inline lossy note, or nil. Never a footnote: a Sheets `.csv` that silently
    /// drops every tab but the first is the failure this exists to name at the point of choosing.
    public let lossyNote: String?

    public init(mimeType: String, fileExtension: String, label: String, lossyNote: String? = nil) {
        self.mimeType = mimeType
        self.fileExtension = fileExtension
        self.label = label
        self.lossyNote = lossyNote
    }
}

/// The Settings control's vocabulary (clause 17). A **family**, not an extension —
/// `settings-workspace-docs.html` offers four families and the sheet resolves family → extension
/// per MIME type, because "Microsoft Office" means `.docx` for a Doc and `.xlsx` for a Sheet.
public enum ExportFamily: String, Sendable, Equatable, CaseIterable {
    case microsoftOffice
    case openDocument
    case pdf
    case markdown

    public var label: String {
        switch self {
        case .microsoftOffice: return "Microsoft Office (.docx, .xlsx, .pptx)"
        case .openDocument: return "OpenDocument"
        case .pdf: return "PDF"
        case .markdown: return "Markdown (documents only)"
        }
    }
}

/// Clause 16 and clause 17 — what an account can export, and what the sheet offers for it.
///
/// **The exportability question is answered ahead of the menu, not at it.** A File Provider
/// activation rule is a static `NSPredicate` in `Info.plist` and cannot call an API at menu time,
/// so the host calls `about.get?fields=exportFormats` once per account per session, stores the
/// result, and each Workspace-native item carries the boolean the predicate tests
/// (`WorkspaceItemShape.canExportKey`). A change in Google's export matrix is therefore reflected
/// on the next enumeration — accepted, because that matrix changes on Google's release cadence
/// rather than the user's.
public struct ExportFormatCatalog: Sendable, Equatable {
    /// Exactly what `about.get` returned: source MIME type → the export MIME types Drive offers.
    public let formats: [String: [String]]

    public init(formats: [String: [String]]) {
        self.formats = formats
    }

    /// The empty catalogue — what an account has before `about.get` has answered. Everything is
    /// unexportable, which is the safe direction: Export Copy is absent rather than offered and
    /// then failing.
    public static let empty = ExportFormatCatalog(formats: [:])

    /// Clause 16's boolean, and the value published onto the item.
    ///
    /// False for a MIME type with no row — including `vnd.google-apps.video`, which `files.export`
    /// rejects with `fileNotExportable` and which clause 1 otherwise makes Workspace-native. No
    /// special case is written for Vids: the empty row is the whole mechanism.
    public func canExport(mimeType: String) -> Bool {
        !targets(forMimeType: mimeType).isEmpty
    }

    /// Clause 17 — the sheet lists **Drive's full reported set** for that MIME type, in a stable
    /// order, not the four the mock draws. The mock is a curated illustration.
    ///
    /// A target Drive reports that this catalogue has no label for is dropped rather than shown as
    /// a raw MIME type: the sheet is a list of formats a person picks from.
    public func targets(forMimeType mimeType: String) -> [ExportTarget] {
        let offered = Set(formats[mimeType] ?? [])
        guard !offered.isEmpty else { return [] }
        return Self.knownTargets
            .filter { offered.contains($0.mimeType) }
    }

    /// Clause 17's family → extension resolution, with the PDF fallback.
    ///
    /// Returns nil only when Drive reports nothing at all for the type — in which case the action
    /// was not offered in the first place.
    public func defaultTarget(
        forMimeType mimeType: String,
        family: ExportFamily
    ) -> ExportTarget? {
        let available = targets(forMimeType: mimeType)
        guard !available.isEmpty else { return nil }
        if let match = available.first(where: { Self.family(of: $0.mimeType) == family }) {
            return match
        }
        // "…falls back to PDF where the family has no member for that type" — Markdown on a
        // Sheet, Office on a Drawing.
        if let pdf = available.first(where: { $0.mimeType == "application/pdf" }) { return pdf }
        return available[0]
    }

    // MARK: - The matrix

    /// `claude-local.md` §2.4's export-target matrix, verbatim from Google's `ref-export-formats`,
    /// as one table. Order here is the order the sheet lists them in, so it is stable across runs
    /// and across accounts rather than following whatever order `about.get` happened to return.
    public static let knownTargets: [ExportTarget] = [
        ExportTarget(
            mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            fileExtension: "docx",
            label: "Word (.docx)"
        ),
        ExportTarget(
            mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            fileExtension: "xlsx",
            label: "Excel (.xlsx)"
        ),
        ExportTarget(
            mimeType: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
            fileExtension: "pptx",
            label: "PowerPoint (.pptx)"
        ),
        ExportTarget(mimeType: "application/pdf", fileExtension: "pdf", label: "PDF"),
        ExportTarget(
            mimeType: "application/vnd.oasis.opendocument.text",
            fileExtension: "odt",
            label: "OpenDocument (.odt)"
        ),
        ExportTarget(
            mimeType: "application/vnd.oasis.opendocument.spreadsheet",
            fileExtension: "ods",
            label: "OpenDocument (.ods)"
        ),
        ExportTarget(
            mimeType: "application/vnd.oasis.opendocument.presentation",
            fileExtension: "odp",
            label: "OpenDocument (.odp)"
        ),
        ExportTarget(mimeType: "text/markdown", fileExtension: "md", label: "Markdown (.md)"),
        ExportTarget(mimeType: "application/rtf", fileExtension: "rtf", label: "Rich Text (.rtf)"),
        ExportTarget(mimeType: "text/plain", fileExtension: "txt", label: "Plain Text (.txt)"),
        ExportTarget(
            mimeType: "application/epub+zip",
            fileExtension: "epub",
            label: "EPUB (.epub)"
        ),
        ExportTarget(mimeType: "application/zip", fileExtension: "zip", label: "Web page (.zip)"),
        ExportTarget(
            mimeType: "text/csv",
            fileExtension: "csv",
            label: "Comma-separated (.csv)",
            lossyNote: "First sheet only"
        ),
        ExportTarget(
            mimeType: "text/tab-separated-values",
            fileExtension: "tsv",
            label: "Tab-separated (.tsv)",
            lossyNote: "First sheet only"
        ),
        ExportTarget(
            mimeType: "image/png",
            fileExtension: "png",
            label: "PNG image (.png)",
            lossyNote: "First slide only"
        ),
        ExportTarget(
            mimeType: "image/jpeg",
            fileExtension: "jpg",
            label: "JPEG image (.jpg)",
            lossyNote: "First slide only"
        ),
        ExportTarget(
            mimeType: "image/svg+xml",
            fileExtension: "svg",
            label: "SVG image (.svg)",
            lossyNote: "First slide only"
        ),
    ]

    /// Which Settings family an export MIME type belongs to. Nil for the targets no family names
    /// — `.rtf`, `.txt`, `.epub`, the zip and the image formats — which are still listed in the
    /// sheet and simply never chosen as a default.
    static func family(of mimeType: String) -> ExportFamily? {
        switch mimeType {
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "application/vnd.openxmlformats-officedocument.presentationml.presentation":
            return .microsoftOffice
        case "application/vnd.oasis.opendocument.text",
            "application/vnd.oasis.opendocument.spreadsheet",
            "application/vnd.oasis.opendocument.presentation":
            return .openDocument
        case "application/pdf":
            return .pdf
        case "text/markdown":
            return .markdown
        default:
            return nil
        }
    }
}
