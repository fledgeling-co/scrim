import AppCore
import SwiftUI

/// R1, R9, R13–R15, R16, R21, R23 — Settings → Advanced.
///
/// The pane is a plain list of fields because that is what it is: four unrelated recoveries that
/// happen to belong on the same screen. Grouping them visually would imply a relationship they do
/// not have, and one of them can relocate a user's files.
///
/// **The three destructive-looking things are not styled as a set.** Collect a report is quiet and
/// reads nothing but state; Rebuild carries the lamp because it is the primary action of its own
/// row; Remove on a stale location is quiet, because the user did not come here looking for it.
public struct AdvancedSettingsView: View {
    /// Everything the pane renders, as one value. The pane owns no state of its own: the verbose
    /// window is read from the shared store on every appearance (R14 — checked on each read, not
    /// held in a timer), and the stale list comes from the launch sweep.
    public struct State: Equatable {
        public var appVersion: String
        public var appBuild: String
        public var osVersion: String
        public var verboseLogging: VerboseLoggingWindow
        public var now: Date
        public var staleLocations: [StaleLocation]
        /// R10 — absent below macOS 15.4, so the control is not rendered at all.
        public var canReportToApple: Bool
        public var alsoReportToApple: Bool
        /// The last thing that happened, shown inline rather than in an alert. R12 forbids an
        /// alert for the Apple request, and there is no reason the other outcomes deserve one.
        public var message: String?

        public init(
            appVersion: String,
            appBuild: String,
            osVersion: String,
            verboseLogging: VerboseLoggingWindow = .off,
            now: Date = Date(),
            staleLocations: [StaleLocation] = [],
            canReportToApple: Bool = AppleDiagnosticReportAvailability.isSupported,
            alsoReportToApple: Bool = false,
            message: String? = nil
        ) {
            self.appVersion = appVersion
            self.appBuild = appBuild
            self.osVersion = osVersion
            self.verboseLogging = verboseLogging
            self.now = now
            self.staleLocations = staleLocations
            self.canReportToApple = canReportToApple
            self.alsoReportToApple = alsoReportToApple
            self.message = message
        }
    }

    private let state: State
    private let onCollectReport: () -> Void
    private let onToggleAlsoReportToApple: (Bool) -> Void
    private let onRebuild: () -> Void
    private let onSetVerboseLogging: (Bool) -> Void
    private let onRemoveStaleLocation: (StaleLocation) -> Void

    public init(
        state: State,
        onCollectReport: @escaping () -> Void,
        onToggleAlsoReportToApple: @escaping (Bool) -> Void = { _ in },
        onRebuild: @escaping () -> Void,
        onSetVerboseLogging: @escaping (Bool) -> Void,
        onRemoveStaleLocation: @escaping (StaleLocation) -> Void = { _ in }
    ) {
        self.state = state
        self.onCollectReport = onCollectReport
        self.onToggleAlsoReportToApple = onToggleAlsoReportToApple
        self.onRebuild = onRebuild
        self.onSetVerboseLogging = onSetVerboseLogging
        self.onRemoveStaleLocation = onRemoveStaleLocation
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(AdvancedSettingsCopy.title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(AuthPalette.ink)

            field(AdvancedSettingsCopy.diagnosticsLabel) {
                Button(AdvancedSettingsCopy.collectReportButton, action: onCollectReport)
                    .buttonStyle(QuietButtonStyle())
                hint(AdvancedSettingsCopy.collectReportHint)
                if state.canReportToApple {
                    Toggle(
                        AdvancedSettingsCopy.alsoReportToAppleLabel,
                        isOn: Binding(
                            get: { state.alsoReportToApple },
                            set: onToggleAlsoReportToApple
                        )
                    )
                    .font(.system(size: 13))
                    .foregroundStyle(AuthPalette.ink)
                    hint(AdvancedSettingsCopy.alsoReportToAppleHint)
                }
            }

            field(AdvancedSettingsCopy.rebuildLabel) {
                Button(AdvancedSettingsCopy.rebuildButton, action: onRebuild)
                    .buttonStyle(LampButtonStyle())
                hint(AdvancedSettingsCopy.rebuildHint)
            }

            if !state.staleLocations.isEmpty {
                field(AdvancedSettingsCopy.staleLocationsLabel) {
                    ForEach(state.staleLocations) { stale in
                        HStack(spacing: 10) {
                            Text(stale.displayName)
                                .font(.system(size: 13))
                                .foregroundStyle(AuthPalette.ink)
                            Spacer(minLength: 12)
                            Button(AdvancedSettingsCopy.removeStaleLocationButton) {
                                onRemoveStaleLocation(stale)
                            }
                            .buttonStyle(QuietButtonStyle())
                        }
                    }
                    hint(AdvancedSettingsCopy.staleLocationHint)
                }
            }

            field(AdvancedSettingsCopy.loggingLabel) {
                Toggle(
                    AdvancedSettingsCopy.verboseLoggingToggle,
                    isOn: Binding(
                        get: { state.verboseLogging.isActive(at: state.now) },
                        set: onSetVerboseLogging
                    )
                )
                .font(.system(size: 13))
                .foregroundStyle(AuthPalette.ink)
                hint(AdvancedSettingsCopy.verboseLoggingHint)
                if let remaining = state.verboseLogging.remaining(at: state.now) {
                    hint(AdvancedSettingsCopy.verboseLoggingRemaining(remaining))
                }
            }

            field("Version") {
                Text("\(state.appVersion) (build \(state.appBuild)) · macOS \(state.osVersion)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(AuthPalette.muted)
            }

            if let message = state.message {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(ScrimColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(width: 560, alignment: .leading)
        .background(AuthPalette.paper)
    }

    @ViewBuilder
    private func field<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(AuthPalette.muted)
                .frame(width: 150, alignment: .trailing)
            VStack(alignment: .leading, spacing: 6) { content() }
            Spacer(minLength: 0)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(AuthPalette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// R16/R24 — the confirmation sheet. It says what macOS does and what it means for the user's
/// files, which is the whole reason it exists: the button's own label cannot carry that.
public struct RebuildConfirmationView: View {
    private let onConfirm: () -> Void
    private let onCancel: () -> Void

    public init(onConfirm: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(AdvancedSettingsCopy.rebuildSheetTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AuthPalette.ink)
            Text(AdvancedSettingsCopy.rebuildSheetBody)
                .font(.system(size: 13))
                .foregroundStyle(ScrimColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(AdvancedSettingsCopy.rebuildCancelButton, action: onCancel)
                    .buttonStyle(QuietButtonStyle())
                Button(AdvancedSettingsCopy.rebuildConfirmButton, action: onConfirm)
                    .buttonStyle(LampButtonStyle())
            }
        }
        .padding(22)
        .frame(width: 420, alignment: .leading)
        .background(AuthPalette.panel)
    }
}
