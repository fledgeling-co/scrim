import SwiftUI

/// The one hand-written half of the token bridge: `Generated/DesignTokens.swift` holds the values,
/// this holds the mechanism.
///
/// Light is the unconditional definition and dark only overrides, matching `tokens.css` and
/// `DESIGN.md` — the appearance is resolved per draw by `NSColor(name:dynamicProvider:)` rather than
/// captured once, so a theme change repaints correctly.
public func tokenColor(light: UInt32, dark: UInt32) -> Color {
    Color(
        nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(scrimHex: isDark ? dark : light)
        }
    )
}

extension NSColor {
    /// `0xRR_GGBB` in, sRGB out. The masks here are bit arithmetic, not colour literals — AC18's
    /// scan looks for six-digit values, which is what a colour is.
    fileprivate convenience init(scrimHex hex: UInt32) {
        self.init(
            srgbRed: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
