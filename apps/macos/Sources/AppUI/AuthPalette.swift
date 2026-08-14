import SwiftUI

/// The DESIGN.md tokens the two auth screens need, as SwiftUI colours.
///
/// The foreground on the lamp **flips** between themes — white on the dark lamp is 2.67:1 and
/// fails — so anything sitting on the lamp uses `onLamp`, never a literal white.
public enum AuthPalette {
    public static let paper = Color(light: 0xFA_F9F7, dark: 0x13_1417)
    public static let panel = Color(light: 0xFF_FFFF, dark: 0x1B_1D21)
    public static let sunk = Color(light: 0xF1_EFEB, dark: 0x0E_0F12)
    public static let ink = Color(light: 0x17_191C, dark: 0xEC_EAE6)
    public static let muted = Color(light: 0x63_6A73, dark: 0x93_9BA5)
    /// The single warm accent. Reserved for the primary action on these screens and nothing
    /// else — spending it on decoration spends the one thing that means something.
    public static let lamp = Color(light: 0xAD_5615, dark: 0xE0_8A3C)
    public static let onLamp = Color(light: 0xFF_FFFF, dark: 0x17_191C)
    public static let bad = Color(light: 0xB4_372E, dark: 0xE0_695E)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return NSColor(hex: isDark ? dark : light)
            }
        )
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// The lamp accent, on the primary action only.
public struct LampButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(AuthPalette.onLamp)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(AuthPalette.lamp.opacity(configuration.isPressed ? 0.85 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Secondary actions stay neutral — a second accent would make neither mean anything.
public struct QuietButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(AuthPalette.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(AuthPalette.sunk.opacity(configuration.isPressed ? 0.7 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}
