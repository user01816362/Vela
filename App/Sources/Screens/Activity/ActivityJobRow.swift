import SwiftUI
import VelaCore
import VelaDesignSystem

/// Action identifier used by `GestureLockedActionButton` so a mid-gesture transition
/// from Cancel to Open or Retry Restore never triggers the newly substituted action.
enum ActivityRowActionKind: String, Hashable, Sendable {
    case cancel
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

/// Renders a single job in Activity with waiting reason, honest progress, gesture-locked
/// action control, collapsed technical details, Explain, and Support Report links.
struct ActivityJobRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var isTechnicalExpanded: Bool = false

    let job: JobRecord
    let isHighlighted: Bool
    let onCancel: @MainActor () -> Void
    let onCheckStatus: @MainActor () -> Void
    let onRetryRestore: @MainActor () -> Void
    let onOpenApp: @MainActor () -> Void
    let onSelectHolderJob: @MainActor (UUID?) -> Void
    let onExplain: @MainActor () -> Void
    let onSupportReport: @MainActor () -> Void

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        VelaGroupedCard(borderTint: isHighlighted ? palette.primaryForeground : nil) {
            VStack(alignment: .leading, spacing: 10) {
                headerRow(palette: palette)
                stageAndWaitingRow(palette: palette)

                if !job.stage.isTerminal {
                    VelaProgressBadge(
                        state: progressState,
                        label: stageLabel
                    )
                }

                if let errorSummary = job.errorSummary, !errorSummary.isEmpty {
                    Text(verbatim: errorSummary)
                        .font(.footnote)
                        .foregroundStyle(
                            job.stage == .restoreIncomplete
                                ? palette.attentionForeground
                                : palette.criticalForeground
                        )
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
        switch job.waitReason {
        case .none:
            EmptyView()
        case .queuePosition(let pos):
            Text(
                "Waiting in queue · Position \(pos)",
                comment: "Job waiting reason showing queue position."
            )
            .font(.footnote)
            .foregroundStyle(palette.secondaryForeground)
        case .waitingForSlot(let holderName, let holderJobID):
            Button {
                onSelectHolderJob(holderJobID)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .accessibilityHidden(true)
                    Text(
                        "Waiting for device slot reserved by \(holderName)",
                        comment: "Waiting reason naming the app holding a reserved slot; tapping inspects that job."
                    )
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.leading)
                }
                .foregroundStyle(palette.attentionForeground)
            }
            .buttonStyle(.plain)
            .frame(minHeight: 44, alignment: .leading)
        case .waitingForAppIDs(let needed, let available):
            Text(
                "Needs \(needed) App IDs · \(available) available",
                comment: "Waiting reason showing required vs available App IDs."
            )
            .font(.footnote)
            .foregroundStyle(palette.attentionForeground)
        case .waitingForNetwork:
            Text("Waiting for network connection", comment: "Job waiting reason when offline.")
                .font(.footnote)
                .foregroundStyle(palette.secondaryForeground)
        case .waitingForKey:
            Text("Waiting for signing key access", comment: "Job waiting reason when signing key is missing.")
                .font(.footnote)
                .foregroundStyle(palette.attentionForeground)
        case .waitingForReconciliation:
            Text(
                "Checking device state before continuing",
                comment: "Job waiting reason while reconciling device state."
            )
            .font(.footnote)
            .foregroundStyle(palette.secondaryForeground)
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
                HStack(spacing: 8) {
                    secondaryUtilityControls
                }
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
        if job.stage == .checkingInstallation {
            return ActivityPrimaryActionDescriptor(
                actionID: .checkStatus,
                title: "Check Status",
                systemImage: "arrow.triangle.2.circlepath",
                role: nil,
                prominence: .standard
            )
        }
        if job.stage == .restoreIncomplete || job.canRetryRestoreOnly {
            return ActivityPrimaryActionDescriptor(
                actionID: .retryRestore,
                title: "Retry Restore",
                systemImage: "arrow.clockwise",
                role: nil,
                prominence: .prominent
            )
        }
        if job.isCancellable && job.stage.allowsCancellation {
            return ActivityPrimaryActionDescriptor(
                actionID: .cancel,
                title: "Cancel",
                systemImage: "xmark",
                role: .destructive,
                prominence: .destructive
            )
        }
        if job.stage == .completed && job.appID != nil {
            return ActivityPrimaryActionDescriptor(
                actionID: .openApp,
                title: "Open Details",
                systemImage: "arrow.up.forward.app",
                role: nil,
                prominence: .standard
            )
        }
        return nil
    }

    private func performPrimaryAction(_ actionID: ActivityRowActionKind) {
        switch actionID {
        case .checkStatus: onCheckStatus()
        case .retryRestore: onRetryRestore()
        case .cancel: onCancel()
        case .openApp: onOpenApp()
        }
    }

    @ViewBuilder
    private var secondaryUtilityControls: some View {
        Button("Explain") {
            onExplain()
        }
        .buttonStyle(.bordered)
        .frame(minHeight: 44)

        Button("Support Report") {
            onSupportReport()
        }
        .buttonStyle(.bordered)
        .frame(minHeight: 44)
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
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryForeground)
                }
            }
            .padding(.top, 6)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(palette.secondaryForeground)
    }

    private var progressState: VelaProgressState {
        VelaProgressState.transfer(
            receivedBytes: job.progress.bytesCompleted,
            totalBytes: job.progress.totalBytes
        )
    }

    private var stageLabel: LocalizedStringResource {
        switch job.stage {
        case .queued: "Queued"
        case .downloading: "Downloading"
        case .verifying: "Verifying"
        case .preparing: "Preparing"
        case .signing: "Signing"
        case .sendingToDevice: "Sending to device"
        case .checkingInstallation: "Checking installation"
        case .backingUp: "Backing up"
        case .restoringData: "Restoring data"
        case .completed: "Completed"
        case .restoreIncomplete: "Installed · Restore incomplete"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }

    private var stageSymbol: String {
        switch job.stage {
        case .completed: "checkmark.circle.fill"
        case .restoreIncomplete: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        case .cancelled: "slash.circle"
        case .checkingInstallation: "questionmark.circle"
        default: "arrow.triangle.2.circlepath"
        }
    }

    private var stageTone: VelaStatusTone {
        switch job.stage {
        case .completed: .positive
        case .restoreIncomplete, .checkingInstallation: .attention
        case .failed: .critical
        default: .neutral
        }
    }
}
