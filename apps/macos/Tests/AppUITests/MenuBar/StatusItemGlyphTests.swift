import AppCore
import SwiftUI
import XCTest

@testable import AppUI

/// AC10 — six status-item states, six distinct 18×18pt template renders, six distinct labels.
///
/// A **template** asset is a single alpha mask: light and dark are the system's tint of the same
/// artwork, so one mask per state is the whole assertion rather than three. Perceptual
/// distinguishability in monochrome is a `design-review` judgement, not a hash comparison, and is
/// signed off there.
@MainActor
final class StatusItemGlyphTests: XCTestCase {
    /// Renders the glyph and reduces it to its alpha coverage — the only channel a template has.
    private func alphaMask(_ state: StatusItemState) throws -> [UInt8] {
        let renderer = ImageRenderer(
            content: StatusItemGlyph(state: state)
                .frame(width: StatusItemGlyph.size, height: StatusItemGlyph.size)
                .foregroundStyle(.black)
        )
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage, "\(state) produced no render")

        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(
            CGContext(
                data: &pixels,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }

    func testAllFifteenPairsOfGlyphsRenderDifferently() throws {
        let states = StatusItemState.allCases
        XCTAssertEqual(states.count, 6)

        var masks: [StatusItemState: [UInt8]] = [:]
        for state in states {
            let mask = try alphaMask(state)
            XCTAssertTrue(mask.contains { $0 > 0 }, "\(state) rendered nothing at all")
            masks[state] = mask
        }

        var comparisons = 0
        for (index, first) in states.enumerated() {
            for second in states[(index + 1)...] {
                comparisons += 1
                XCTAssertNotEqual(masks[first], masks[second], "\(first) and \(second) render identically")
            }
        }
        XCTAssertEqual(comparisons, 15, "every pair is compared, not just the neighbours")
    }

    func testAllFifteenPairsOfAccessibilityLabelsDiffer() {
        let states = StatusItemState.allCases
        let labels = states.map { MenuBarCopy.statusItemLabel($0) }

        var comparisons = 0
        for (index, first) in labels.enumerated() {
            for second in labels[(index + 1)...] {
                comparisons += 1
                XCTAssertNotEqual(first, second)
            }
        }
        XCTAssertEqual(comparisons, 15)
        XCTAssertEqual(Set(labels).count, 6)
    }

    /// The labels are **activity, not materialization**. The status item's weave closes while work
    /// runs; it is not a meter of how much of the Drive is on this Mac, and the mock's own header
    /// contradicts its idle card on exactly that axis.
    func testLabelsDescribeActivityNotWhereTheFilesAre() {
        for state in StatusItemState.allCases {
            let label = MenuBarCopy.statusItemLabel(state).lowercased()
            XCTAssertFalse(label.contains("local"), "\(state): \(label)")
            XCTAssertFalse(label.contains("cloud"), "\(state): \(label)")
            XCTAssertFalse(label.contains("on this mac"), "\(state): \(label)")
            XCTAssertTrue(label.hasPrefix("scrim,"), "\(state): \(label)")
        }
        XCTAssertEqual(MenuBarCopy.statusItemLabel(.idle), "Scrim, up to date")
        XCTAssertEqual(MenuBarCopy.statusItemLabel(.complete), "Scrim, just finished")
    }

    /// Clause 24 — `syncing` is the only animated state.
    func testOnlySyncingIsAnimated() {
        for state in StatusItemState.allCases {
            XCTAssertEqual(state.isAnimated, state == .syncing, "\(state)")
        }
    }

    /// One movement per period, so the glyph drawn mid-cycle is not the static one — which is what
    /// makes it perceivable, and what B2 measures the cost of.
    ///
    /// The **direction inverted** with the 2026-08-15 re-authoring, and that is the assertion
    /// rather than an incidental detail. The weave rose as it closed; two panels *converge*, so
    /// the value falls. A test still asserting a rise would have been asserting the old device.
    func testTheAnimatedFillMovesOverTime() {
        let base = Date(timeIntervalSinceReferenceDate: 0)
        let early = StatusItemGlyph.animatedFillHeight(at: base)
        let later = StatusItemGlyph.animatedFillHeight(at: base.addingTimeInterval(1.2))
        XCTAssertNotEqual(early, later)
        XCTAssertLessThan(later, early, "the panels converge; the stagger closes rather than opens")
        XCTAssertEqual(early, StatusItemGlyph.idleStagger, accuracy: 0.001, "it starts at the mark")
    }
}
