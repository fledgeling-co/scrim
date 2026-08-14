import AppCore
import SwiftUI

/// The popover's shared parts, matching `design/mocks/html/_scrim.css`.
///
/// **Type floor.** `_scrim.css` sets the mono state vocabulary at 10px and section titles at 10px;
/// spec clause 23 says no text below 11pt and `DESIGN.md` says never below 11px. The spec wins, so
/// everything here bottoms out at 11pt. Per-row transfer state is always the mono face with tabular
/// figures — it is a status vocabulary, not prose.
public enum MenuBarMetrics {
    public static let popoverWidth: CGFloat = 320
    public static let windowWidth: CGFloat = 520
    /// Clause 23's floor.
    public static let smallestType: CGFloat = 11
    public static let bodyType: CGFloat = 13
    public static let denseType: CGFloat = 12
}

extension Font {
    /// Mono with tabular figures, for every number and every state word.
    static func scrimMono(_ size: CGFloat = MenuBarMetrics.smallestType) -> Font {
        .system(size: size, design: .monospaced).monospacedDigit()
    }
}

/// A popover section: hairline-separated, 11/14 padding.
public struct MenuBarSection<Content: View>: View {
    private let title: String?
    private let content: Content

    public init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.scrimMono())
                    .kerning(0.8)
                    .textCase(.uppercase)
                    .foregroundStyle(ScrimColor.muted)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ScrimColor.line2).frame(height: 1)
        }
    }
}

/// One list row: optional glyph, name, optional mono state, optional meta, optional trailing action.
public struct MenuBarRow<Trailing: View>: View {
    private let icon: String?
    private let name: String
    private let state: (text: String, tone: TransferStateTone)?
    private let meta: String?
    private let trailing: Trailing

    public init(
        icon: String? = nil,
        name: String,
        state: (text: String, tone: TransferStateTone)? = nil,
        meta: String? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.icon = icon
        self.name = name
        self.state = state
        self.meta = meta
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Text(icon)
                    .font(.system(size: MenuBarMetrics.smallestType))
                    .foregroundStyle(ScrimColor.muted)
                    .frame(width: 12)
            }
            Text(name)
                .font(.system(size: MenuBarMetrics.denseType))
                .foregroundStyle(ScrimColor.ink)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let state {
                Text(state.text)
                    .font(.scrimMono())
                    .foregroundStyle(state.tone.color)
            }
            if let meta {
                Text(meta)
                    .font(.scrimMono())
                    .foregroundStyle(ScrimColor.muted)
            }
            trailing
        }
        .padding(.vertical, 6)
    }
}

/// `.st-done` / `.st-active` / `.st-waiting` / `.st-error`. The lamp is reserved for
/// materialization and progress, which is why only the active state carries it.
public enum TransferStateTone {
    case active
    case waiting
    case done
    case error

    var color: Color {
        switch self {
        case .active: return ScrimColor.lamp
        case .waiting: return ScrimColor.muted
        case .done: return ScrimColor.good
        case .error: return ScrimColor.bad
        }
    }

    public static func tone(for state: TransferRowState) -> TransferStateTone {
        switch state {
        case .active: return .active
        case .waiting: return .waiting
        case .complete: return .done
        case .failed: return .error
        case .cancelled: return .waiting
        }
    }
}

/// The lamp-filled progress bar. Static by construction: the width is the value, not an animation.
public struct MenuBarProgressBar: View {
    private let fraction: Double

    public init(fraction: Double) {
        self.fraction = min(1, max(0, fraction))
    }

    public var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(ScrimColor.sunk)
                RoundedRectangle(cornerRadius: 2)
                    .fill(ScrimColor.lamp)
                    .frame(width: geometry.size.width * fraction)
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

/// A bordered notice. `tone` follows `DESIGN.md`: only a genuine fault is `bad`.
public struct MenuBarNotice: View {
    public enum Tone {
        case neutral
        case bad
        case lamp
    }

    private let tone: Tone
    private let title: String?
    private let message: String

    public init(tone: Tone = .neutral, title: String? = nil, body: String) {
        self.tone = tone
        self.title = title
        self.message = body
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title {
                Text(title)
                    .font(.system(size: MenuBarMetrics.denseType, weight: .semibold))
                    .foregroundStyle(ScrimColor.ink)
            }
            Text(message)
                .font(.system(size: MenuBarMetrics.denseType))
                .foregroundStyle(ScrimColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: ScrimRadius.md, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ScrimRadius.md, style: .continuous)
                .stroke(border, lineWidth: 1)
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: return ScrimColor.sunk
        case .bad: return ScrimColor.bad.opacity(0.12)
        case .lamp: return ScrimColor.lampBg
        }
    }

    private var border: Color {
        switch tone {
        case .neutral: return ScrimColor.line
        case .bad: return ScrimColor.bad
        case .lamp: return ScrimColor.lamp
        }
    }
}

/// The state pill on an account row.
public struct MenuBarPill: View {
    private let text: String
    private let pill: AccountPill

    public init(text: String, pill: AccountPill) {
        self.text = text
        self.pill = pill
    }

    public var body: some View {
        Text(text)
            .font(.scrimMono())
            .kerning(0.5)
            .textCase(.uppercase)
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(foreground.opacity(0.12))
            .clipShape(Capsule())
    }

    private var foreground: Color {
        switch pill {
        case .syncing: return ScrimColor.cool
        case .paused: return ScrimColor.muted
        case .needsAction, .signedOut: return ScrimColor.bad
        case .complete: return ScrimColor.good
        case .idle: return ScrimColor.muted
        }
    }
}

/// The neutral popover button (`.btn`).
public struct MenuBarButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: MenuBarMetrics.denseType))
            .foregroundStyle(ScrimColor.ink)
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(configuration.isPressed ? ScrimColor.sunk : ScrimColor.panel)
            .clipShape(RoundedRectangle(cornerRadius: ScrimRadius.sm, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: ScrimRadius.sm, style: .continuous)
                    .stroke(ScrimColor.line, lineWidth: 1)
            }
    }
}

/// The lamp lives on the primary action and nothing else.
public struct MenuBarPrimaryButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: MenuBarMetrics.denseType, weight: .semibold))
            .foregroundStyle(ScrimColor.onLamp)
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(configuration.isPressed ? ScrimColor.lamp2 : ScrimColor.lamp)
            .clipShape(RoundedRectangle(cornerRadius: ScrimRadius.sm, style: .continuous))
    }
}
