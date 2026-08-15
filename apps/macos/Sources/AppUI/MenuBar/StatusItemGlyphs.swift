import AppCore
import SwiftUI

/// The six status-item glyphs (`design/mocks/html/menubar-icon-states.html`, clause 3).
///
/// Drawn as a **template**: one alpha mask, tinted by the system, so light and dark are the same
/// artwork and there is nothing here to get wrong per appearance.
///
/// The device is the app icon's, and that is the point of the 2026-08-15 re-authoring: **the same
/// panel drawn twice and staggered**, at the master's own proportions scaled into this 18-unit
/// space. Idle is the app icon exactly, so the resting state of the status item and the identity
/// of the app are one mark. The panels **converge** as work completes — staggered means
/// outstanding, converging means transferring, aligned into one means everything is local.
///
/// It replaced a 45° weave that closed from the bottom. The weave was retired from the icon for
/// measured reasons (as a template mask its strands resolved to an even wash; fog fell 20.5% →
/// 6.1% when it came out), and a status item drawing a device the mark no longer uses is two marks
/// for one app.
///
/// **Paused and error are badged rather than cut.** An earlier attempt knocked the bar and the
/// cross straight through the panels; built and rendered, paused became a hamburger stack and
/// error cut the figure into four triangles, both worse than what they replaced. A badge keeps the
/// mark intact and puts the state beside it. The two badges differ in **outline** — a circle and a
/// triangle — not merely in what is knocked out of them, because at 16px an interior detail is
/// gone and only the silhouette survives.
///
/// The weave was an activity mark and so is this: idle is "up to date", complete is "just
/// finished", and no label claims files are local or cloud-only.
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

    /// The stagger `syncing` draws at when it is **not** animating, and the only state that reads
    /// this — every other state fixes its own geometry.
    ///
    /// Deliberately not the idle stagger. Setting it there made a still `syncing` render pixel for
    /// pixel identical to `idle`, which the fifteen-pairs test caught immediately: reduced motion,
    /// or a screenshot, would have shown "up to date" while a transfer was running. Mid-convergence
    /// says the same thing as the animation does, held still.
    static let staticFillHeight: CGFloat = 1.5

    /// The stagger at rest — the app icon's own, so an idle status item *is* the mark.
    static let idleStagger: CGFloat = 2.95

    /// The live stagger, closing once per period and starting again.
    ///
    /// It **decreases**: the panels converge as work completes, where the weave version rose as it
    /// closed. Same single movement per period, and the same reason for it — a state change made
    /// perceivable is the only motion `DESIGN.md` admits.
    static func animatedFillHeight(at date: Date) -> CGFloat {
        let period: Double = 2.4
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
        return idleStagger * (1 - 0.85 * CGFloat(phase / period))
    }

    private func canvas(fillHeight offset: CGFloat) -> some View {
        Canvas { context, size in
            let scale = size.width / 18

            // The master's geometry (`design/icon/build_icon.py`) scaled from its 1024 canvas into
            // this 18-unit one, so the status item is the same shape as the app icon rather than a
            // drawing of it: panels 9.77 × 10.90 at radius 1.51, full stagger 2.95, figure centred
            // at (9, 8.755).
            let panelW: CGFloat = 9.77
            let panelH: CGFloat = 10.90
            let panelR: CGFloat = 1.51
            let centre = CGPoint(x: 9, y: 8.755)
            let knockout: CGFloat = 0.53

            /// The two panels at a given stagger, keeping the figure optically centred: both move,
            /// rather than the front one sliding off a fixed back one, so converging does not walk
            /// the mark across its own box.
            func panels(_ stagger: CGFloat, _ shrink: CGFloat = 1, at c: CGPoint = centre)
                -> (back: CGRect, front: CGRect, radius: CGFloat)
            {
                let w = panelW * shrink
                let h = panelH * shrink
                let bx = c.x - (w + stagger) / 2
                let by = c.y - (h + stagger) / 2
                return (
                    CGRect(x: bx * scale, y: by * scale, width: w * scale, height: h * scale),
                    CGRect(
                        x: (bx + stagger) * scale, y: (by + stagger) * scale,
                        width: w * scale, height: h * scale
                    ),
                    panelR * shrink * scale
                )
            }

            /// Both panels filled, with the front one knocked out of the back plus a hairline of
            /// clear. A template has two useful values and no third, so the stagger has to survive
            /// as geometry: grey is partial alpha, which at 18pt reads as fog rather than detail.
            func drawPair(
                _ p: (back: CGRect, front: CGRect, radius: CGFloat),
                in context: inout GraphicsContext
            ) {
                let gap = knockout * scale
                let cut = Path(
                    roundedRect: p.front.insetBy(dx: -gap, dy: -gap),
                    cornerRadius: p.radius + gap
                )
                var back = context
                back.clip(to: cut, options: .inverse)
                back.fill(
                    Path(roundedRect: p.back, cornerRadius: p.radius), with: .color(.primary))
                context.fill(
                    Path(roundedRect: p.front, cornerRadius: p.radius), with: .color(.primary))
            }

            /// The badged states shrink the mark and move it up-left, then clear a ring around the
            /// badge so the two never touch at any size.
            func drawBadged(
                _ badge: Path, clearing footprint: Path, glyph: Path,
                in context: inout GraphicsContext
            ) {
                var marked = context
                marked.clip(to: footprint, options: .inverse)
                drawPair(
                    panels(StatusItemGlyph.idleStagger * 0.72, 0.72, at: CGPoint(x: 7.35, y: 7.35)),
                    in: &marked)

                var badged = context
                badged.clip(to: glyph, options: .inverse)
                badged.fill(badge, with: .color(.primary))
            }

            let badgeCentre = CGPoint(x: 13.3 * scale, y: 13.3 * scale)
            let badgeRadius = 4.1 * scale

            switch state {
            case .idle:
                drawPair(panels(Self.idleStagger), in: &context)

            case .syncing:
                // `offset` is the live stagger: full at rest, closing toward zero.
                drawPair(panels(offset), in: &context)

            case .complete:
                let p = panels(0)
                context.fill(
                    Path(roundedRect: p.front, cornerRadius: p.radius), with: .color(.primary))

            case .paused:
                var bars = Path()
                for dx in [-1.65, 0.4] as [CGFloat] {
                    bars.addRoundedRect(
                        in: CGRect(
                            x: badgeCentre.x + dx * scale, y: badgeCentre.y - 2.05 * scale,
                            width: 1.25 * scale, height: 4.1 * scale
                        ),
                        cornerSize: CGSize(width: 0.6 * scale, height: 0.6 * scale)
                    )
                }
                drawBadged(
                    Path(ellipseIn: CGRect(
                        x: badgeCentre.x - badgeRadius, y: badgeCentre.y - badgeRadius,
                        width: badgeRadius * 2, height: badgeRadius * 2)),
                    clearing: Path(ellipseIn: CGRect(
                        x: badgeCentre.x - badgeRadius - 0.7 * scale,
                        y: badgeCentre.y - badgeRadius - 0.7 * scale,
                        width: (badgeRadius + 0.7 * scale) * 2,
                        height: (badgeRadius + 0.7 * scale) * 2)),
                    glyph: bars,
                    in: &context
                )

            case .error:
                // A triangle, not a second circle: paused and error have to differ in outline,
                // because at 16px whatever is knocked out of a badge is gone and only its
                // silhouette is left to tell them apart.
                func triangle(_ grow: CGFloat) -> Path {
                    let t: CGFloat = 4.9 * scale
                    var path = Path()
                    path.move(to: CGPoint(x: badgeCentre.x, y: badgeCentre.y - t * 0.62 - grow))
                    path.addLine(
                        to: CGPoint(
                            x: badgeCentre.x + t * 0.72 + grow, y: badgeCentre.y + t * 0.5 + grow))
                    path.addLine(
                        to: CGPoint(
                            x: badgeCentre.x - t * 0.72 - grow, y: badgeCentre.y + t * 0.5 + grow))
                    path.closeSubpath()
                    return path
                }
                var mark = Path()
                mark.addRoundedRect(
                    in: CGRect(
                        x: badgeCentre.x - 0.6 * scale, y: badgeCentre.y - 1.5 * scale,
                        width: 1.2 * scale, height: 2.35 * scale),
                    cornerSize: CGSize(width: 0.58 * scale, height: 0.58 * scale))
                mark.addEllipse(
                    in: CGRect(
                        x: badgeCentre.x - 0.7 * scale, y: badgeCentre.y + 1.15 * scale,
                        width: 1.4 * scale, height: 1.4 * scale))
                drawBadged(
                    triangle(0), clearing: triangle(0.85 * scale), glyph: mark, in: &context)

            case .signedOut:
                // Hollow, not dashed: a dash pattern disintegrates at 16px while filled-versus-
                // hollow survives it. No account, so nothing to hold.
                let p = panels(Self.idleStagger)
                context.stroke(
                    Path(roundedRect: p.back, cornerRadius: p.radius),
                    with: .color(.primary), lineWidth: 1.15 * scale)
                context.stroke(
                    Path(roundedRect: p.front, cornerRadius: p.radius),
                    with: .color(.primary), lineWidth: 1.15 * scale)
            }
        }
    }

    @MainActor
    public static func image(for state: StatusItemState) -> NSImage {
        let view = StatusItemGlyph(state: state, isAnimating: false)
            .foregroundStyle(Color.black)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        guard let nsImage = renderer.nsImage else {
            let fallback = NSImage(size: NSSize(width: size, height: size))
            fallback.isTemplate = true
            return fallback
        }
        nsImage.isTemplate = true
        return nsImage
    }
}

