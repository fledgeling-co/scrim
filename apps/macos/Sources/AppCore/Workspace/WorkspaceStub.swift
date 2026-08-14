import Foundation

/// Clause 3's bytes, and clause 8's `documentSize`.
///
/// UTF-8 JSON whose only required key is `url` — the Drive `webViewLink`. `doc_id` (the Drive
/// `fileId`) is also written. **`resource_key` and `email` are not**, and their absence is a
/// decision rather than an omission: no source in the corpus establishes either key, and `email`
/// would put an account identifier inside a file body that is itself uploaded to Drive
/// (Open question 6).
///
/// **The key order is fixed and the encoder is hand-rolled for that reason.** `JSONEncoder`
/// orders a dictionary's keys by whatever the hash seed produced this launch, so the same item
/// would yield different bytes on different runs — and the bytes are the input to clause 10's
/// `contentVersion`, which would then move for no reason on every restart and redownload every
/// Google Doc in the domain.
public enum WorkspaceStub {
    /// The stub for one document. `url` first, `doc_id` second, always.
    public static func bytes(url: String, documentId: String) -> Data {
        let body = "{\"url\":\(quote(url)),\"doc_id\":\(quote(documentId))}"
        return Data(body.utf8)
    }

    /// Nil when the row carries no `webViewLink` — clause 3 makes `url` required, so there is no
    /// honest stub without one. `WorkspaceStubProvider` turns that into a presented error rather
    /// than staging a link that opens nothing.
    public static func bytes(forFileId fileId: String, webViewLink: String?) -> Data? {
        guard let webViewLink, !webViewLink.isEmpty else { return nil }
        return bytes(url: webViewLink, documentId: fileId)
    }

    /// Clause 8 — the byte length of the generated stub, which is what the item reports as its
    /// size. Zero where there is no stub to generate.
    public static func byteLength(forFileId fileId: String, webViewLink: String?) -> Int64 {
        Int64(bytes(forFileId: fileId, webViewLink: webViewLink)?.count ?? 0)
    }

    /// RFC 8259 string escaping. Written out rather than borrowed from `JSONSerialization`
    /// because that API takes a top-level container and hands back an ordering we do not control.
    static func quote(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}
