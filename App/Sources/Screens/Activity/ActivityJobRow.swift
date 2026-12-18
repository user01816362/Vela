import SwiftUI
import VelaCore
import VelaDesignSystem

/// Action identifier used by `GestureLockedActionButton` so a mid-gesture transition
/// from Pause or Cancel to Review & Sign never triggers the newly substituted action.
enum ActivityRowActionKind: String, Hashable, Sendable {
    case cancel
    case pause
    case resume
    case restart
    case reviewAndSign
    case checkStatus
    case retryRestore
    case openApp
}

private struct ActivityPrimaryActionDescriptor {
    let actionID: ActivityRowActionKind
    let title: LocalizedStringResource
    let systemImage: String
    let role: ButtonRole?
    let prominence: VelaActionProminence
}

/// Renders a single job in Activity with waiting/paused reason, honest progress, gesture-locked
/// primary control, cancel/utility actions, collapsed technical details, Explain, and Support Report.
struct ActivityJobRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var isTechnicalExpanded: Bool = false

    let job: JobRecord
    let isHighlighted: Bool
    let isPausedDownload: Bool
    let hasServerResumeData: Bool
    let canPauseDownload: Bool
    let hasDownloadedPackageForReview: Bool
    let onPause: @MainActor () -> Void
    let onResume: @MainActor () -> Void
    let onReviewAndSign: @MainActor () -> Void
    let onCancel: @MainActor () -> Void
    let onCheckStatus: @MainActor () -> Void
    let onRetryRestore: @MainActor () -> Void
    let onOpenApp: @MainActor () -> Void
    let onSelectHolderJob: @MainActor (UUID?) -> Void
    let onExplain: @MainActor () -> Void
    let onSupportReport: @MainActor () -> Void

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme, mode: appearanceMode,
            contrast: colorSchemeContrast, reduceTransparency: reduceTransparency
        )

        VelaGroupedCard(borderTint: isHighlighted ? palette.primaryForeground : nil) {
            VStack(alignment: .leading, spacing: 10) {
                headerRow(palette: palette)
                stageAndWaitingRow(palette: palette)

                if !job.stage.isTerminal {
                    VelaProgressBadge(state: progressState, label: stageLabel)
                }

                if let errorSummary = job.errorSummary, !errorSummary.isEmpty {
                    Text(verbatim: errorSummary)
                        .font(.footnote)
                        .foregroundStyle(job.stage == .restoreIncomplete ? palette.attentionForeground : palette.criticalForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }

                actionControlsRow(palette: palette)
                technicalDetailsDisclosure(palette: palette)
            }
        }
    }

    private func headerRow(palette: VelaPalette) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VelaAppIconBadge(appName: job.appName, size: .compact)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: job.appName)
                    .font(.headline)
                    .foregroundStyle(palette.primaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
                LTRIsolatedText(job.bundleIdentifier, font: .caption, isSelectable: false)
                    .foregroundStyle(palette.secondaryForeground)
            }
            Spacer(minLength: 8)
            VelaStatusTag(stageLabel, systemImage: stageSymbol, tone: stageTone)
        }
    }

    @ViewBuilder
    private func stageAndWaitingRow(palette: VelaPalette) -> some View {
        if isPausedDownload && !job.stage.isTerminal {
            if hasServerResumeData {
                Text("Download paused · Ready to resume", comment: "Subtitle when a paused download has valid server resume data.")
                    .font(.footnote).foregroundStyle(palette.secondaryForeground)
            } else {
                Text("Download paused · Server requires restart", comment: "Subtitle when a paused download must restart from zero.")
                    .font(.footnote).foregroundStyle(palette.secondaryForeground)
            }
        } else {
            switch job.waitReason {
            case .none:
                EmptyView()
            case .queuePosition(let pos):
                Text("Waiting in queue · Position \(pos)", comment: "Job waiting reason showing queue position.")
                    .font(.footnote).foregroundStyle(palette.secondaryForeground)
            case .waitingForSlot(let holderName, let holderJobID):
                Button { onSelectHolderJob(holderJobID) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath").accessibilityHidden(true)
                        Text("Waiting for device slot reserved by \(holderName)", comment: "Waiting reason naming the app holding a reserved slot; tapping inspects that job.")
                            .font(.footnote.weight(.medium)).multilineTextAlignment(.leading)
                    }
                    .foregroundStyle(palette.attentionForeground)
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44, alignment: .leading)
            case .waitingForAppIDs(let needed, let available):
                Text("Needs \(needed) App IDs · \(available) available", comment: "Waiting reason showing required vs available App IDs.")
                    .font(.footnote).foregroundStyle(palette.attentionForeground)
            case .waitingForNetwork:
                Text("Waiting for network connection", comment: "Job waiting reason when offline.")
                    .font(.footnote).foregroundStyle(palette.secondaryForeground)
            case .waitingForKey:
                Text("Waiting for signing key access", comment: "Job waiting reason when signing key is missing.")
                    .font(.footnote).foregroundStyle(palette.attentionForeground)
            case .waitingForReconciliation:
                Text("Checking device state before continuing", comment: "Job waiting reason while reconciling device state.")
                    .font(.footnote).foregroundStyle(palette.secondaryForeground)
            }
        }
    }

    private func actionControlsRow(palette: VelaPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                primaryActionControl
                secondaryUtilityControls
            }
            VStack(alignment: .leading, spacing: 8) {
                primaryActionControl
                HStack(spacing: 8) { secondaryUtilityControls }
            }
        }
    }

    @ViewBuilder
    private var primaryActionControl: some View {
        if let descriptor = resolvedPrimaryAction {
            GestureLockedActionButton(
                actionID: descriptor.actionID,
                title: descriptor.title,
                systemImage: descriptor.systemImage,
                role: descriptor.role,
                prominence: descriptor.prominence
            ) {
                performPrimaryAction(descriptor.actionID)
            }
        }
    }

    private var resolvedPrimaryAction: ActivityPrimaryActionDescriptor? {
        if job.stage == .completed && hasDownloadedPackageForReview {
            return ActivityPrimaryActionDescriptor(
                actionID: .reviewAndSign, title: "Review & Sign",
                systemImage: "signature", role: nil, prominence: .prominent
            )
        }
        if job.stage == .downloading && canPauseDownload {
            return ActivityPrimaryActionDescriptor(
                actionID: .pause, title: "Pause",
                systemImage: "pause.fill", role: nil, prominence: .standard
            )
        }
        if isPausedDownload && !job.stage.isTerminal {
            if hasServerResumeData {
                return ActivityPrimaryActionDescriptor(
                    actionID: .resume, title: "Resume",
                    systemImage: "play.fill", role: nil, prominence: .prominent
                )
            }
            return ActivityPrimaryActionDescriptor(
                actionID: .restart, title: "Restart",
                systemImage: "arrow.clockwise", role: nil, prominence: .prominent
            )
        }
        if job.stage == .checkingInstallation {
            return ActivityPrimaryActionDescriptor(
                actionID: .checkStatus, title: "Check Status",
                systemImage: "arrow.triangle.2.circlepath", role: nil, prominence: .standard
            )
        }
        if job.stage == .restoreIncomplete || job.canRetryRestoreOnly {
            return ActivityPrimaryActionDescriptor(
                actionID: .retryRestore, title: "Retry Restore",
                systemImage: "arrow.clockwise", role: nil, prominence: .prominent
            )
        }
        if job.isCancellable && job.stage.allowsCancellation {
            return ActivityPrimaryActionDescriptor(
                actionID: .cancel, title: "Cancel",
                systemImage: "xmark", role: .destructive, prominence: .destructive
            )
        }
        if job.stage == .completed && job.appID != nil {
            return ActivityPrimaryActionDescriptor(
                actionID: .openApp, title: "Open Details",
                systemImage: "arrow.up.forward.app", role: nil, prominence: .standard
            )
        }
        return nil
    }

    private var showsSecondaryCancelButton: Bool {
        guard job.isCancellable && job.stage.allowsCancellation else { return false }
        guard let primary = resolvedPrimaryAction?.actionID else { return false }
        return primary == .pause || primary == .resume || primary == .restart
    }

    private func performPrimaryAction(_ actionID: ActivityRowActionKind) {
        switch actionID {
        case .pause: onPause()
        case .resume, .restart: onResume()
        case .reviewAndSign: onReviewAndSign()
        case .checkStatus: onCheckStatus()
        case .retryRestore: onRetryRestore()
        case .cancel: onCancel()
        case .openApp: onOpenApp()
        }
    }

    @ViewBuilder
    private var secondaryUtilityControls: some View {
        if showsSecondaryCancelButton {
            Button("Cancel", role: .destructive, action: onCancel)
                .buttonStyle(.bordered).frame(minHeight: 44)
        }
        Button("Explain", action: onExplain)
            .buttonStyle(.bordered).frame(minHeight: 44)
        Button("Support Report", action: onSupportReport)
            .buttonStyle(.bordered).frame(minHeight: 44)
    }

    private func technicalDetailsDisclosure(palette: VelaPalette) -> some View {
        DisclosureGroup("Technical Details", isExpanded: $isTechnicalExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                AdaptiveDetailRow("Job ID", technicalValue: job.id.uuidString)
                AdaptiveDetailRow("Outcome", technicalValue: job.outcome.rawValue)
                AdaptiveDetailRow("Stage", technicalValue: job.stage.rawValue)
                if let digest = job.artifactDigest, !digest.isEmpty {
                    AdaptiveDetailRow("SHA-256", technicalValue: String(digest.prefix(16)))
                }
                if let category = job.errorCategory {
                    AdaptiveDetailRow("Category", technicalValue: category.rawValue)
                }
                AdaptiveDetailRow("Updated") {
                    Text(job.updatedAt, format: .dateTime.month().day().hour().minute().second())
                        .font(.caption.monospacedDigit()).foregroundStyle(palette.secondaryForeground)
                }
            }
            .padding(.top, 6)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(palette.secondaryForeground)
    }

    private var progressState: VelaProgressState {
        VelaProgressState.transfer(receivedBytes: job.progress.bytesCompleted, totalBytes: job.progress.totalBytes)
    }

    private var stageLabel: LocalizedStringResource {
        if isPausedDownload && !job.stage.isTerminal { return "Paused" }
        switch job.stage {
        case .queued: return "Queued"
        case .downloading: return "Downloading"
        case .verifying: return "Verifying"
        case .preparing: return "Preparing"
        case .signing: return "Signing"
        case .sendingToDevice: return "Sending to device"
        case .checkingInstallation: return "Checking installation"
        case .backingUp: return "Backing up"
        case .restoringData: return "Restoring data"
        case .completed: return "Completed"
        case .restoreIncomplete: return "Installed · Restore incomplete"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        }
    }

    private var stageSymbol: String {
        if isPausedDownload && !job.stage.isTerminal { return "pause.circle.fill" }
        switch job.stage {
        case .completed: return "checkmark.circle.fill"
        case .restoreIncomplete: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.octagon.fill"
        case .cancelled: return "slash.circle"
        case .checkingInstallation: return "questionmark.circle"
        default: return "arrow.triangle.2.circlepath"
        }
    }

    private var stageTone: VelaStatusTone {
        if isPausedDownload && !job.stage.isTerminal { return .attention }
        switch job.stage {
        case .completed: return .positive
        case .restoreIncomplete, .checkingInstallation: return .attention
        case .failed: return .critical
        default: return .neutral
        }
    }
}
