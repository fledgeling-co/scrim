import AppCore
import SwiftUI

/// The six status-item glyphs (`design/mocks/html/menubar-icon-states.html`, clause 3).
///
/// Drawn as a **template**: one alpha mask, tinted by the system, so light and dark are the same
/// artwork and there is nothing here to get wrong per appearance. The device is `DESIGN.md`'s fill
/// boundary — an open gauze above a materialized fill, divided by a line — and the weave closes
/// from the bottom as work completes.
///
/// The weave is an **activity** mark, not a materialization meter: idle is "up to date", complete is
/// "just finished", and no label claims files are local or cloud-only.
public struct StatusItemGlyph: View {
    private let state: StatusItemState
    /// Clause 24 — `syncing` is the only animated state, and it animates only while a transfer is in
    /// flight and the user has not asked for less motion.
    private let isAnimating: Bool

    public init(state: StatusItemState, isAnimating: Bool = false) {
        self.state = state
        self.isAnimating = isAnimating
    }

    public static let size: CGFloat = 18

    public var body: some View {
        Group {
            if isAnimating && state.isAnimated {
                TimelineView(.animation) { context in
                    canvas(fillHeight: Self.animatedFillHeight(at: context.date))
                }
            } else {
                canvas(fillHeight: Self.staticFillHeight)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityElement()
        .accessibilityLabel(MenuBarCopy.statusItemLabel(state))
    }

    /// The syncing glyph's solid band, in the mock's 18-unit space.
    static let staticFillHeight: CGFloat = 6

    static func animatedFillHeight(at date: Date) -> CGFloat {
        let period: Double = 2.4
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
        // A single rise per period: the weave closing, then starting again — a state change made
        // perceivable, which is the only motion `DESIGN.md` admits.
        return 2 + 6 * CGFloat(phase / period)
    }

    private func canvas(fillHeight: CGFloat) -> some View {
        Canvas { context, size in
            let scale = size.width / 18
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * scale, y: y * scale)
            }
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: x * scale, y: y * scale, width: w * scale, height: h * scale)
            }

            let frameRect = box(2, 2, 14, 14)
            let radius = 3.5 * scale
            let frame = Path(roundedRect: frameRect, cornerRadius: radius)

            switch state {
            case .idle:
                context.stroke(frame, with: .color(.primary), lineWidth: 1.3 * scale)
                weave(in: context, rect: frameRect, scale: scale, opacity: 0.5)

            case .syncing:
                context.stroke(frame, with: .color(.primary), lineWidth: 1.3 * scale)
                let fill = box(2, 16 - fillHeight, 14, fillHeight)
                context.fill(Path(fill), with: .color(.primary.opacity(0.92)))
                weave(
                    in: context,
                    rect: box(2, 2, 14, 14 - fillHeight),
                    scale: scale,
                    opacity: 0.5
                )

            case .complete:
                // Solid: nothing outstanding. No badge, no colour.
                context.fill(frame, with: .color(.primary.opacity(0.9)))

            case .paused:
                context.stroke(frame, with: .color(.primary), lineWidth: 1.3 * scale)
                // The weave is drawn in two bands so the bar reads as a gap through it. A template
                // has one channel, so a "knockout" fill would be opaque, not empty.
                weave(in: context, rect: box(2, 2, 14, 5.5), scale: scale, opacity: 0.35)
                weave(in: context, rect: box(2, 10.5, 14, 5.5), scale: scale, opacity: 0.35)
                context.fill(
                    Path(roundedRect: box(1, 8, 16, 2), cornerRadius: 1 * scale),
                    with: .color(.primary)
                )

            case .error:
                context.stroke(frame, with: .color(.primary), lineWidth: 1.3 * scale)
                weave(in: context, rect: frameRect, scale: scale, opacity: 0.35)
                var cross = Path()
                cross.move(to: point(5, 5))
                cross.addLine(to: point(13, 13))
                cross.move(to: point(13, 5))
                cross.addLine(to: point(5, 13))
                context.stroke(
                    cross,
                    with: .color(.primary),
                    style: StrokeStyle(lineWidth: 1.6 * scale, lineCap: .round)
                )

            case .signedOut:
                // Empty frame — no account, so no weave at all.
                context.stroke(
                    frame,
                    with: .color(.primary),
                    style: StrokeStyle(
                        lineWidth: 1.3 * scale,
                        dash: [2.5 * scale, 2 * scale]
                    )
                )
            }
        }
    }

    /// The 45° gauze, at the mock's 3-unit pitch.
    private func weave(
        in context: GraphicsContext,
        rect: CGRect,
        scale: CGFloat,
        opacity: Double
    ) {
        guard rect.height > 0, rect.width > 0 else { return }
        var context = context
        context.clip(to: Path(rect))
        var lines = Path()
        let pitch = 3 * scale
        var offset = rect.minX - rect.height
        while offset <= rect.maxX + rect.height {
            lines.move(to: CGPoint(x: offset, y: rect.minY))
            lines.addLine(to: CGPoint(x: offset + rect.height, y: rect.maxY))
            lines.move(to: CGPoint(x: offset + rect.height, y: rect.minY))
            lines.addLine(to: CGPoint(x: offset, y: rect.maxY))
            offset += pitch
        }
        context.stroke(
            lines,
            with: .color(.primary.opacity(opacity)),
            lineWidth: 0.6 * scale
        )
    }
}
