import SwiftUI

/// The DESIGN.md tokens the two auth screens need, as SwiftUI colours.
///
/// The values now come from `Generated/DesignTokens.swift`, generated from
/// `packages/design-tokens/src/tokens.mjs` — the single source (BP §22). They were literals here
/// until SCR-0008 AC18 made a hex colour anywhere under `apps/macos/Sources` a test failure.
///
/// The foreground on the lamp **flips** between themes — white on the dark lamp is 2.67:1 and
/// fails — so anything sitting on the lamp uses `onLamp`, never a literal white.
public enum AuthPalette {
    public static let paper = ScrimColor.paper
    public static let panel = ScrimColor.panel
    public static let sunk = ScrimColor.sunk
    public static let ink = ScrimColor.ink
    public static let muted = ScrimColor.muted
    /// The single warm accent. Reserved for the primary action on these screens and nothing
    /// else — spending it on decoration spends the one thing that means something.
    public static let lamp = ScrimColor.lamp
    public static let onLamp = ScrimColor.onLamp
    public static let bad = ScrimColor.bad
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
