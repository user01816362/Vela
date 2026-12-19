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

/// Renders a single job in Activity with an icon-first header, single clean status/transfer
/// line, honest linear progress bar, one gesture-locked primary pill, compact ellipsis menu
/// for secondary actions, and swipe-to-cancel on active rows.
struct ActivityJobRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale

    @State private var isTechnicalExpanded: Bool = false

    let job: JobRecord
    let iconImage: Image?
    let iconAccentHex: String?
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

        VelaGroupedCard(borderTint: isHighlighted ? palette.brandAccent : nil) {
            VStack(alignment: .leading, spacing: 10) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        identityRow(palette: palette)
                        trailingControls(palette: palette)
                    }
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        identityRow(palette: palette)
                        Spacer(minLength: 6)
                        trailingControls(palette: palette)
                    }
                }

                if !job.stage.isTerminal {
                    progressBar(palette: palette)
                }

                if let errorSummary = job.errorSummary, !errorSummary.isEmpty {
                    Text(verbatim: errorSummary)
                        .font(.footnote)
                        .foregroundStyle(job.stage == .restoreIncomplete ? palette.attentionForeground : palette.criticalForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if isTechnicalExpanded {
                    technicalDetailsSection(palette: palette)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if job.isCancellable && job.stage.allowsCancellation {
                Button("Cancel", systemImage: "xmark.circle", role: .destructive, action: onCancel)
            }
        }
    }

    private func identityRow(palette: VelaPalette) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VelaAppIconBadge(
                appName: job.appName, image: iconImage,
                artworkColor: iconAccentHex.flatMap(VelaRGBColor.init(hex:)), size: .custom(48)
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: job.appName)
                    .font(.headline)
                    .foregroundStyle(palette.primaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
                statusSubtitle(palette: palette)
            }
        }
    }

    @ViewBuilder
    private func statusSubtitle(palette: VelaPalette) -> some View {
        if isPausedDownload && !job.stage.isTerminal {
            if hasServerResumeData {
                Text("Download paused · Ready to resume", comment: "Subtitle when a paused download has valid server resume data.")
                    .font(.footnote.monospacedDigit()).foregroundStyle(palette.attentionForeground)
            } else {
                Text("Download paused · Server requires restart", comment: "Subtitle when a paused download must restart from zero.")
                    .font(.footnote.monospacedDigit()).foregroundStyle(palette.attentionForeground)
            }
        } else if case .waitingForSlot(let holderName, let holderJobID) = job.waitReason, !job.stage.isTerminal {
            Button { onSelectHolderJob(holderJobID) } label: {
                Text("Waiting for device slot reserved by \(holderName)", comment: "Waiting reason naming the app holding a reserved slot; tapping inspects that job.")
                    .font(.footnote.weight(.medium)).foregroundStyle(palette.attentionForeground)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
        } else if let waitingText = nonInteractiveWaitSubtitle {
            Text(waitingText)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(isAttentionWaitReason ? palette.attentionForeground : palette.secondaryForeground)
                .fixedSize(horizontal: false, vertical: true)
        } else if !job.stage.isTerminal && job.stage == .downloading {
            transferSubtitle(palette: palette)
        } else {
            Text(stageLabel)
                .font(.footnote.monospacedDigit().weight(job.stage.isTerminal ? .medium : .regular))
                .foregroundStyle(stageTone == .neutral ? palette.secondaryForeground : palette.foregroundColor(for: stageTone))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func transferSubtitle(palette: VelaPalette) -> some View {
        let format = ByteCountFormatStyle(style: .file, locale: locale)
        let received = max(job.progress.bytesCompleted, 0).formatted(format)

        return Group {
            if let total = job.progress.totalBytes, total > 0 {
                let totalStr = total.formatted(format)
                Text("\(Text(stageLabel)) · \(received) of \(totalStr)", comment: "Activity row live transfer subtitle — first variable is stage title, second is received bytes, third is total bytes.")
            } else if job.progress.bytesCompleted > 0 {
                Text("\(Text(stageLabel)) · \(received)", comment: "Activity row live transfer subtitle when total size is unknown — first variable is stage title, second is received bytes.")
            } else {
                Text(stageLabel)
            }
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(palette.secondaryForeground)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func progressBar(palette: VelaPalette) -> some View {
        let barTint = isPausedDownload ? palette.attentionForeground : palette.brandAccent
        if let fraction = job.progress.fraction {
            ProgressView(value: min(max(fraction, 0.0), 1.0))
                .progressViewStyle(.linear)
                .tint(barTint)
        } else if !isPausedDownload {
            ProgressView()
                .progressViewStyle(.linear)
                .tint(barTint)
        }
    }

    private func trailingControls(palette: VelaPalette) -> some View {
        HStack(spacing: 4) {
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

            Menu {
                if job.isCancellable && job.stage.allowsCancellation {
                    Button("Cancel", systemImage: "xmark.circle", role: .destructive, action: onCancel)
                    Divider()
                }
                Button("Explain", systemImage: "questionmark.circle", action: onExplain)
                Button("Support Report", systemImage: "doc.text.magnifyingglass", action: onSupportReport)
                Divider()
                Button(
                    isTechnicalExpanded
                        ? LocalizedStringResource("Hide Technical Details", comment: "Menu item inside an Activity job row collapsing its technical metadata.")
                        : "Technical Details",
                    systemImage: "info.circle"
                ) {
                    isTechnicalExpanded.toggle()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(palette.secondaryForeground)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("More Job Actions", comment: "Accessible label for the compact ellipsis menu on an Activity job row."))
        }
    }

    private func technicalDetailsSection(palette: VelaPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            AdaptiveDetailRow("Bundle Identifier", technicalValue: job.bundleIdentifier)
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
        .padding(.top, 2)
    }

    private var nonInteractiveWaitSubtitle: LocalizedStringResource? {
        guard !job.stage.isTerminal else { return nil }
        switch job.waitReason {
        case .none, .waitingForSlot: return nil
        case .queuePosition(let pos): return LocalizedStringResource("Waiting in queue · Position \(pos)", comment: "Job waiting reason showing queue position.")
        case .waitingForAppIDs(let needed, let available): return LocalizedStringResource("Needs \(needed) App IDs · \(available) available", comment: "Waiting reason showing required vs available App IDs.")
        case .waitingForNetwork: return LocalizedStringResource("Waiting for network connection", comment: "Job waiting reason when offline.")
        case .waitingForKey: return LocalizedStringResource("Waiting for signing key access", comment: "Job waiting reason when signing key is missing.")
        case .waitingForReconciliation: return LocalizedStringResource("Checking device state before continuing", comment: "Job waiting reason while reconciling device state.")
        }
    }

    private var isAttentionWaitReason: Bool {
        switch job.waitReason {
        case .waitingForAppIDs, .waitingForKey, .waitingForSlot: true
        default: false
        }
    }

    private var resolvedPrimaryAction: ActivityPrimaryActionDescriptor? {
        if job.stage == .completed && hasDownloadedPackageForReview {
            return ActivityPrimaryActionDescriptor(actionID: .reviewAndSign, title: "Review & Sign", systemImage: "signature", role: nil, prominence: .prominent)
        }
        if job.stage == .downloading && canPauseDownload {
            return ActivityPrimaryActionDescriptor(actionID: .pause, title: "Pause", systemImage: "pause.fill", role: nil, prominence: .standard)
        }
        if isPausedDownload && !job.stage.isTerminal {
            if hasServerResumeData {
                return ActivityPrimaryActionDescriptor(actionID: .resume, title: "Resume", systemImage: "play.fill", role: nil, prominence: .prominent)
            }
            return ActivityPrimaryActionDescriptor(actionID: .restart, title: "Restart", systemImage: "arrow.clockwise", role: nil, prominence: .prominent)
        }
        if job.stage == .checkingInstallation {
            return ActivityPrimaryActionDescriptor(actionID: .checkStatus, title: "Check Status", systemImage: "arrow.triangle.2.circlepath", role: nil, prominence: .standard)
        }
        if job.stage == .restoreIncomplete || job.canRetryRestoreOnly {
            return ActivityPrimaryActionDescriptor(actionID: .retryRestore, title: "Retry Restore", systemImage: "arrow.clockwise", role: nil, prominence: .prominent)
        }
        if job.isCancellable && job.stage.allowsCancellation {
            return ActivityPrimaryActionDescriptor(actionID: .cancel, title: "Cancel", systemImage: "xmark", role: .destructive, prominence: .destructive)
        }
        if job.stage == .completed && job.appID != nil {
            return ActivityPrimaryActionDescriptor(actionID: .openApp, title: "Open Details", systemImage: "arrow.up.forward.app", role: nil, prominence: .standard)
        }
        return nil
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
