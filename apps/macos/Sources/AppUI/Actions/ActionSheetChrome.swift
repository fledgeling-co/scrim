import AppCore
import SwiftUI

/// The container the FileProviderUI controller hosts, and the one place a terminate decision is
/// expressed as a callback rather than scattered across views.
///
/// Every path shows something before it ends: the header asks for "some sort of feedback, even if
/// the action doesn't require interaction", and a view service that appears and vanishes with no
/// frame reads as a crash.
public struct ActionSheetChrome: View {
    private let screen: ActionScreen
    private let confirm: () -> Void
    private let cancel: () -> Void
    private let acknowledge: () -> Void

    public init(
        screen: ActionScreen,
        confirm: @escaping () -> Void,
        cancel: @escaping () -> Void,
        acknowledge: @escaping () -> Void
    ) {
        self.screen = screen
        self.confirm = confirm
        self.cancel = cancel
        self.acknowledge = acknowledge
    }

    public var body: some View {
        switch screen {
        case let .nothingToKeepOffline(names, covered):
            WorkspaceDocSheet(
                skippedDocumentNames: names,
                alreadyCoveredCount: covered,
                dismiss: acknowledge
            )

        case let .keepOfflineConfirmation(model, names):
            PinPreflightView(
                model: model,
                skippedDocumentNames: names,
                confirm: confirm,
                cancel: cancel
            )

        case let .keepOfflineScheduling(model, names):
            // Below the warn threshold there is nothing to decide, so the same content is shown
            // with the outcome already chosen — the user still sees what was committed to, which
            // is what makes a pin different from a download that happens silently.
            PinPreflightView(
                model: model,
                skippedDocumentNames: names,
                confirm: confirm,
                cancel: cancel
            )

        case let .keepOfflineBlocked(model):
            PinBlockedView(model: model, dismiss: acknowledge)

        case let .openedInDrive(itemName):
            ActionNoticeView(
                title: ActionCopy.openedInDrive(itemName),
                detail: nil,
                dismiss: acknowledge
            )

        case let .delegated(identifier):
            ActionNoticeView(
                title: ActionCopy.delegated(identifier),
                detail: nil,
                dismiss: acknowledge
            )

        case let .failure(message):
            ActionNoticeView(
                title: ActionCopy.failureTitle,
                detail: message,
                dismiss: acknowledge
            )
        }
    }
}

/// A one-line result with a dismissal. Used for feedback and for a failure we have already
/// presented ourselves.
struct ActionNoticeView: View {
    let title: String
    let detail: String?
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: ScrimSpace.md) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ScrimColor.ink)
            if let detail {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(ScrimColor.ink)
            }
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
