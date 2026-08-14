import Foundation

/// R9 — is this actually an image, decided **from the leading bytes**.
///
/// `Content-Type` is never consulted, and that is the whole point: the bytes arrive over the
/// network into a sandboxed extension, and a server that says `image/png` over an HTML error page
/// is the ordinary shape of an expired-link redirect, not an attack. Handing that to the system as
/// a thumbnail is at best a broken preview and at worst a decode of attacker-chosen bytes.
public enum ImageContainer: String, Sendable {
    case png, jpeg, gif, bmp, tiff, webp, heif
}

public enum ImageSignature {
    /// Enough for every signature below. WebP and HEIF are the long ones: both need 12 bytes.
    public static let inspectedByteCount = 16

    public static func container(of bytes: Data) -> ImageContainer? {
        let head = [UInt8](bytes.prefix(inspectedByteCount))
        guard head.count >= 2 else { return nil }

        func matches(_ signature: [UInt8], at offset: Int = 0) -> Bool {
            guard head.count >= offset + signature.count else { return false }
            return Array(head[offset..<(offset + signature.count)]) == signature
        }

        if matches([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if matches([0xFF, 0xD8, 0xFF]) { return .jpeg }
        if matches(Array("GIF87a".utf8)) || matches(Array("GIF89a".utf8)) { return .gif }
        if matches([0x42, 0x4D]) { return .bmp }
        // TIFF, both byte orders. Image I/O reads either.
        if matches([0x49, 0x49, 0x2A, 0x00]) || matches([0x4D, 0x4D, 0x00, 0x2A]) { return .tiff }
        // RIFF container with a WEBP fourcc at offset 8. The RIFF header alone is also WAV and AVI.
        if matches(Array("RIFF".utf8)), matches(Array("WEBP".utf8), at: 8) { return .webp }
        // ISO base media with an HEIF-family brand. Drive serves HEIC thumbnails for HEIC sources.
        if matches(Array("ftyp".utf8), at: 4) {
            let brand = String(decoding: head[8..<min(12, head.count)], as: UTF8.self)
            if ["heic", "heix", "hevc", "heim", "heis", "hevm", "mif1", "msf1", "avif"]
                .contains(brand)
            {
                return .heif
            }
        }
        return nil
    }
}
