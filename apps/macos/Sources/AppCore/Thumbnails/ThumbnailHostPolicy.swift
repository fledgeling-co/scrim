import Foundation

/// R5 — where a credentialed thumbnail GET may be sent, as a **named constant matched on label
/// boundaries**.
///
/// The failure this exists to stop is specific: the GET carries the account's OAuth bearer token,
/// so a request to a host we did not vet hands that token to whoever owns it. A `contains("google")`
/// test passes `googleusercontent.com.attacker.test`, which is precisely the host an attacker would
/// register — so matching is equality or a dot-prefixed suffix, never a substring and never a regex.
///
/// Not in any source. Standard practice, recorded in the spec's "beyond the brief" table.
public enum ThumbnailHostPolicy {
    /// The whole list. Adding to it is a security decision and belongs in a diff someone reads.
    public static let allowedHosts: [String] = [
        "googleusercontent.com",
        "google.com",
        "googleapis.com",
    ]

    /// `https` only. A `thumbnailLink` reached over `http` would put the bearer token on the wire
    /// in clear text, which is the same disclosure by a different route.
    public static func allows(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host else { return false }
        return allows(host: host)
    }

    public static func allows(host: String) -> Bool {
        // A trailing dot is a legal absolute FQDN and `a.google.com.` resolves to the same host as
        // `a.google.com`, so it is stripped rather than being a way past the suffix test.
        var normalised = host.lowercased()
        while normalised.hasSuffix(".") { normalised.removeLast() }
        guard !normalised.isEmpty else { return false }
        return allowedHosts.contains { allowed in
            normalised == allowed || normalised.hasSuffix(".\(allowed)")
        }
    }
}
