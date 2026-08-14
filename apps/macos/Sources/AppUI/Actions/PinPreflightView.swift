import AppCore
import SwiftUI

/// The pre-flight, with real figures (R25) — `finder-preflight-alert.html`.
///
/// **The confirm button reads "Keep offline", never "OK"** (`DESIGN.md` §Writing: buttons say the
/// outcome). It is deliberately not presented beside a Free Up Space control: eviction is instant
/// and partial, pinning is a tracked commitment, and two buttons of equal weight are wrong about
/// the product.
public struct PinPreflightView: View {
    private let model: PinPreflightModel
    private let skippedDocumentNames: [String]
    private let confirm: () -> Void
    private let cancel: () -> Void

    public init(
        model: PinPreflightModel,
        skippedDocumentNames: [String] = [],
        confirm: @escaping () -> Void,
        cancel: @escaping () -> Void
    ) {
        self.model = model
        self.skippedDocumentNames = skippedDocumentNames
        self.confirm = confirm
        self.cancel = cancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: ScrimSpace.md) {
            Text(ActionCopy.preflightTitle(itemName: model.itemName))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ScrimColor.ink)

            Text(
                ActionCopy.preflightBody(
                    itemCount: model.itemCount,
                    byteCount: model.byteCount,
                    isExact: model.isExact
                )
            )
            .font(.system(size: 13))
            .foregroundStyle(ScrimColor.ink)

            // The figure that stops the mistake, in mono because it is a measurement.
            Text(ActionCopy.freeSpaceAfter(model.freeSpaceAfter, of: model.totalCapacity))
                .font(.system(size: 12.5, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(ScrimColor.muted)

            if let skipped = ActionCopy.skippedDocuments(skippedDocumentNames) {
                Text(skipped)
                    .font(.system(size: 12.5))
                    .foregroundStyle(ScrimColor.muted)
            }

            Text(ActionCopy.preflightResume)
                .font(.system(size: 12.5))
                .foregroundStyle(ScrimColor.muted)

            HStack(spacing: ScrimSpace.sm) {
                Spacer()
                Button(ActionCopy.preflightCancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(ActionCopy.preflightConfirm, action: confirm)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(ScrimSpace.lg)
        .frame(minWidth: 420, alignment: .leading)
        .background(ScrimColor.panel)
    }
}

/// R28 — the pin is refused before anything is scheduled, and both real figures are shown so the
/// user can see what would have to change.
public struct PinBlockedView: View {
    private let model: PinPreflightModel
    private let dismiss: () -> Void

    public init(model: PinPreflightModel, dismiss: @escaping () -> Void) {
        self.model = model
        self.dismiss = dismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: ScrimSpace.md) {
            Text(ActionCopy.blockedTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ScrimColor.ink)

            Text(
                ActionCopy.blockedBody(
                    byteCount: model.byteCount,
                    freeNow: model.freeSpaceNow
                )
            )
            .font(.system(size: 13))
            .foregroundStyle(ScrimColor.ink)

            HStack {
                Spacer()
                Button(ActionCopy.dismiss, action: dismiss)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(ScrimSpace.lg)
        .frame(minWidth: 420, alignment: .leading)
        .background(ScrimColor.panel)
    }
}
