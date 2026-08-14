// GENERATED from packages/design-tokens/src/tokens.mjs — do not hand-edit (BP §22).
// Regenerate with: pnpm --filter @scrim/design-tokens build
//
// The same tokens as tokens.css, in CSS form, for Swift that emits a stylesheet rather than a
// SwiftUI view. Exempt from spec-SCR-0008 AC18 for the same reason DesignTokens.swift is: this
// is where the literals are allowed to live because this is where they are generated.

/// DESIGN.md § Palette as `#RRGGBB` strings.
public enum ScrimTokenHex {
    public static let paper = "#FAF9F7"
    public static let panel = "#FFFFFF"
    public static let sunk = "#F1EFEB"
    public static let ink = "#17191C"
    public static let ink2 = "#4A5058"
    public static let muted = "#636A73"
    public static let line = "#E3E3E1"
    public static let line2 = "#ECECEA"
    public static let lamp = "#AD5615"
    public static let lamp2 = "#E08A3C"
    public static let lampBg = "#F4ECE5"
    public static let onLamp = "#FFFFFF"
    public static let onLamp2 = "#17191C"
    public static let cool = "#2F6FA8"
    public static let good = "#2E7D53"
    public static let warn = "#9A6B12"
    public static let bad = "#B4372E"

    /// Dark-mode overrides. A token absent here keeps its light value.
    public enum Dark {
        public static let paper = "#131417"
        public static let panel = "#1B1D21"
        public static let sunk = "#0E0F12"
        public static let ink = "#ECEAE6"
        public static let ink2 = "#B6BCC4"
        public static let muted = "#939BA5"
        public static let line = "#2D2E30"
        public static let line2 = "#222325"
        public static let lamp = "#E08A3C"
        public static let lamp2 = "#F0A55E"
        public static let lampBg = "#30251C"
        public static let onLamp = "#17191C"
        public static let onLamp2 = "#17191C"
        public static let cool = "#6BA6DC"
        public static let good = "#57B07E"
        public static let warn = "#D2A03F"
        public static let bad = "#E0695E"
    }
}
