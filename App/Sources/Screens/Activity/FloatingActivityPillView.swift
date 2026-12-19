import SwiftUI
import VelaCore
import VelaDesignSystem

/// Adaptive iOS 27 Liquid Glass activity pill.
///
/// Inside `TabView.tabViewBottomAccessory`, renders directly on the system-supplied glass
/// capsule and adapts seamlessly between `.expanded` and minimized `.inline` placements.
/// In iPad split view (`isStandaloneGlass: true`), wraps itself in `VelaGlassBar`.
public struct FloatingActivityPillView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.appearsActive) private var appearsActive

    public let coordinator: VelaAppCoordinator
    public let isStandaloneGlass: Bool

    public init(coordinator: VelaAppCoordinator, isStandaloneGlass: Bool = false) {
        self.coordinator = coordinator
        self.isStandaloneGlass = isStandaloneGlass
    }

    private var isActivitySheetOpen: Bool {
        if case .activity = coordinator.router.activeSheet {
            return true
        }
        return false
    }

    private var primaryActiveJob: JobRecord? {
        coordinator.activity.activeJobs.first { $0.stage == .downloading }
            ?? coordinator.activity.activeJobs.first
    }

    private var isInlinePlacement: Bool {
        !isStandaloneGlass && placement == .inline
    }

    private var shouldDisplayStandalone: Bool {
        !isActivitySheetOpen && primaryActiveJob != nil
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        if isStandaloneGlass {
            Group {
                if shouldDisplayStandalone, let job = primaryActiveJob {
                    standalonePillButton(for: job, palette: palette)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: shouldDisplayStandalone)
        } else if let job = primaryActiveJob {
            accessoryPillButton(for: job, palette: palette)
        }
    }

    private func accessoryPillButton(for job: JobRecord, palette: VelaPalette) -> some View {
        let activeCount = coordinator.activity.activeWorkCount
        return Button {
            coordinator.router.activeSheet = .activity(selectedJobID: job.id)
        } label: {
            Group {
                if isInlinePlacement {
                    inlineContent(for: job, palette: palette)
                } else {
                    expandedContent(for: job, activeCount: activeCount, palette: palette)
                }
            }
            .padding(.horizontal, isInlinePlacement ? 10 : 14)
            .padding(.vertical, isInlinePlacement ? 6 : 8)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(appearsActive ? 1.0 : 0.72)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel(for: job, activeCount: activeCount))
        .accessibilityHint(
            Text(
                "Opens the Activity queue.",
                comment: "VoiceOver hint for tapping the floating Activity pill."
            )
        )
    }

    private func standalonePillButton(for job: JobRecord, palette: VelaPalette) -> some View {
        let activeCount = coordinator.activity.activeWorkCount
        return Button {
            coordinator.router.activeSheet = .activity(selectedJobID: job.id)
        } label: {
            VelaGlassBar(interactive: true, horizontalPadding: 14, verticalPadding: 10) {
                expandedContent(for: job, activeCount: activeCount, palette: palette)
                    .frame(minHeight: 40)
            }
        }
        .buttonStyle(.plain)
        .opacity(appearsActive ? 1.0 : 0.72)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel(for: job, activeCount: activeCount))
        .accessibilityHint(
            Text(
                "Opens the Activity queue.",
                comment: "VoiceOver hint for tapping the floating Activity pill."
            )
        )
    }

    private func expandedContent(for job: JobRecord, activeCount: Int, palette: VelaPalette) -> some View {
        let isPaused = coordinator.store.pausedJobIDs.contains(job.id)
        return HStack(spacing: 10) {
            ActivityPillAppIcon(
                appName: job.appName,
                image: resolvedIconImage(for: job),
                dimension: 32,
                palette: palette
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: job.appName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryForeground)
                    .lineLimit(1)

                stageSubtitle(for: job, isPaused: isPaused)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryForeground)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if activeCount > 1 {
                Text(
                    "\(activeCount) active",
                    comment: "Compact badge inside the floating Activity pill showing total active job count."
                )
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.secondaryForeground)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background {
                    Capsule(style: .continuous).fill(palette.subtleFill)
                }
            }

            ActivityCircularProgressRing(
                fraction: job.progress.fraction,
                isPaused: isPaused,
                dimension: 22,
                trackColor: palette.subtleFill,
                pausedColor: palette.attentionForeground
            )

            Image(systemName: "chevron.up")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.tertiaryForeground)
                .accessibilityHidden(true)
        }
    }

    private func inlineContent(for job: JobRecord, palette: VelaPalette) -> some View {
        let isPaused = coordinator.store.pausedJobIDs.contains(job.id)
        return HStack(spacing: 8) {
            ActivityPillAppIcon(
                appName: job.appName,
                image: resolvedIconImage(for: job),
                dimension: 22,
                palette: palette
            )

            Text(verbatim: job.appName)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.primaryForeground)
                .lineLimit(1)

            Spacer(minLength: 4)

            ActivityCircularProgressRing(
                fraction: job.progress.fraction,
                isPaused: isPaused,
                dimension: 18,
                trackColor: palette.subtleFill,
                pausedColor: palette.attentionForeground
            )
        }
    }

    private func resolvedIconImage(for job: JobRecord) -> Image? {
        guard let appID = job.appID,
              let record = coordinator.library.record(id: appID) else {
            return nil
        }
        return AppIconCache.shared.image(
            forRelativePath: record.iconRelativePath,
            rootDirectory: coordinator.fileStore.rootDirectory
        )
    }

    private func stageSubtitle(for job: JobRecord, isPaused: Bool) -> Text {
        if isPaused {
            return Text("Paused", comment: "Compact status caption in the floating Activity pill when a job is paused.")
        }
        let stageText = stageTitle(for: job.stage)
        if let fraction = job.progress.fraction {
            let percent = fraction.formatted(.percent.precision(.fractionLength(0)))
            return Text(
                "\(Text(stageText)) · \(percent)",
                comment: "Activity pill live stage and completion percentage — first variable is stage, second is formatted percentage."
            )
        }
        return Text(stageText)
    }

    private func stageTitle(for stage: JobStage) -> LocalizedStringResource {
        switch stage {
        case .queued: "Waiting in queue"
        case .downloading: "Downloading"
        case .verifying: "Verifying"
        case .preparing: "Preparing"
        case .signing: "Signing"
        case .sendingToDevice: "Sending to device"
        case .checkingInstallation: "Checking install"
        case .backingUp: "Backing up"
        case .restoringData: "Restoring data"
        case .completed: "Completed"
        case .restoreIncomplete: "Restore Incomplete"
        case .failed: "Needs attention"
        case .cancelled: "Cancelled"
        }
    }

    private func accessibilityLabel(for job: JobRecord, activeCount: Int) -> Text {
        Text(
            "Activity: \(job.appName), \(activeCount) active",
            comment: "VoiceOver label for the floating Activity progress pill — first variable is app name, second is active task count."
        )
    }
}

private struct ActivityPillAppIcon: View {
    let appName: String
    let image: Image?
    let dimension: CGFloat
    let palette: VelaPalette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: dimension * 0.24, style: .continuous)
        Group {
            if let image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Color.accentColor.opacity(palette.isOLEDBlack ? 0.26 : 0.16)
                    Text(verbatim: String(appName.prefix(1)).localizedUppercase)
                        .font(dimension >= 30 ? .footnote.weight(.bold) : .caption2.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .frame(width: dimension, height: dimension)
        .clipShape(shape)
        .overlay {
            shape.stroke(palette.hairlineSeparator, lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }
}

private struct ActivityCircularProgressRing: View {
    let fraction: Double?
    let isPaused: Bool
    let dimension: CGFloat
    let trackColor: Color
    let pausedColor: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(trackColor, lineWidth: 2.5)

            if let fraction {
                Circle()
                    .trim(from: 0, to: min(1.0, max(0.05, fraction)))
                    .stroke(
                        isPaused ? pausedColor : Color.accentColor,
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            } else if isPaused {
                Image(systemName: "pause.fill")
                    .font(.caption2)
                    .foregroundStyle(pausedColor)
            } else {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .frame(width: dimension, height: dimension)
        .accessibilityHidden(true)
    }
}
