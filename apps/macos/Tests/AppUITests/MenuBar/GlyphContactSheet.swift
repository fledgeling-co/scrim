#if DEBUG
    import AppCore
    import SwiftUI
    import XCTest

    @testable import AppUI

    /// Writes the shipping glyphs to PNGs so they can be **looked at** at the sizes they ship at.
    ///
    /// Skipped unless `SCRIM_GLYPH_SHEET` names a directory. It is not an assertion and does not
    /// gate anything: the fifteen-pairs test proves the states differ, and no test can tell whether
    /// a mark is any good. The previous attempt at this family passed every assertion and was
    /// reverted because 128px rendering looked fine and 16px did not, which is exactly the thing
    /// only looking catches.
    final class GlyphContactSheet: XCTestCase {
        @MainActor
        func testWriteContactSheet() throws {
            guard let out = ProcessInfo.processInfo.environment["SCRIM_GLYPH_SHEET"] else {
                throw XCTSkip("set SCRIM_GLYPH_SHEET to a directory to write the sheet")
            }
            let directory = URL(fileURLWithPath: out)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)

            // The glyph fixes its own 18pt frame, so an outer `.frame` only centres it in a
            // larger canvas. Varying `renderer.scale` is what actually changes the rendered size:
            // scale 1 is the 18pt status item as it ships, and scale 8 is the same pixels enlarged
            // to look at rather than a redraw at another size.
            for state in StatusItemState.allCases {
                for size in [1, 2, 8] as [CGFloat] {
                    let renderer = ImageRenderer(
                        content: StatusItemGlyph(state: state)
                            .foregroundStyle(.black)
                    )
                    renderer.scale = size
                    guard let image = renderer.cgImage else { continue }
                    let url = directory.appendingPathComponent("\(state)-\(Int(size)).png")
                    let destination = CGImageDestinationCreateWithURL(
                        url as CFURL, "public.png" as CFString, 1, nil)
                    if let destination {
                        CGImageDestinationAddImage(destination, image, nil)
                        CGImageDestinationFinalize(destination)
                    }
                }
            }
        }
    }
#endif
