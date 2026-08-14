// GENERATED from packages/design-tokens/src/tokens.mjs — do not hand-edit (BP §22).
// Regenerate with: pnpm --filter @scrim/design-tokens build
//
// The single source of colour for every macOS surface (spec-SCR-0008 clause 23). This is the
// ONLY file under apps/macos/Sources allowed to contain a hex colour literal, and AC18 scans
// the rest of the tree to keep it that way. The foreground on the lamp FLIPS between themes —
// white on the dark lamp is 2.67:1 and fails — so anything sitting on the lamp uses `onLamp`.
import SwiftUI

/// DESIGN.md § Palette, generated.
public enum ScrimColor {
    public static let paper = tokenColor(light: 0xFA_F9F7, dark: 0x13_1417)
    public static let panel = tokenColor(light: 0xFF_FFFF, dark: 0x1B_1D21)
    public static let sunk = tokenColor(light: 0xF1_EFEB, dark: 0x0E_0F12)
    public static let ink = tokenColor(light: 0x17_191C, dark: 0xEC_EAE6)
    public static let ink2 = tokenColor(light: 0x4A_5058, dark: 0xB6_BCC4)
    public static let muted = tokenColor(light: 0x63_6A73, dark: 0x93_9BA5)
    public static let line = tokenColor(light: 0xE3_E3E1, dark: 0x2D_2E30)
    public static let line2 = tokenColor(light: 0xEC_ECEA, dark: 0x22_2325)
    public static let lamp = tokenColor(light: 0xAD_5615, dark: 0xE0_8A3C)
    public static let lamp2 = tokenColor(light: 0xE0_8A3C, dark: 0xF0_A55E)
    public static let lampBg = tokenColor(light: 0xF4_ECE5, dark: 0x30_251C)
    public static let onLamp = tokenColor(light: 0xFF_FFFF, dark: 0x17_191C)
    public static let onLamp2 = tokenColor(light: 0x17_191C, dark: 0x17_191C)
    public static let cool = tokenColor(light: 0x2F_6FA8, dark: 0x6B_A6DC)
    public static let good = tokenColor(light: 0x2E_7D53, dark: 0x57_B07E)
    public static let warn = tokenColor(light: 0x9A_6B12, dark: 0xD2_A03F)
    public static let bad = tokenColor(light: 0xB4_372E, dark: 0xE0_695E)
}

/// DESIGN.md spacing scale, in points.
public enum ScrimSpace {
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 16
    public static let lg: CGFloat = 24
    public static let xl: CGFloat = 40
}

/// DESIGN.md corner radii, in points.
public enum ScrimRadius {
    public static let sm: CGFloat = 5
    public static let md: CGFloat = 8
    public static let lg: CGFloat = 12
}
