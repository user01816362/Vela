import SwiftUI
import VelaCore
import VelaDesignSystem

/// Compact, non-blocking floating Liquid Glass activity pill shown above the bottom edge
/// whenever background work is running and `ActivitySheet` is closed.
public struct FloatingActivityPillView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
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

    private var shouldDisplay: Bool {
        !isActivitySheetOpen && primaryActiveJob != nil
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let activeCount = coordinator.activity.activeWorkCount

        Group {
            if shouldDisplay, let job = primaryActiveJob {
                Button {
                    coordinator.router.activeSheet = .activity(selectedJobID: job.id)
                } label: {
                    VelaGlassBar(interactive: true, horizontalPadding: 14, verticalPadding: 10) {
                        HStack(spacing: 12) {
                            VelaProgressBadge(
                                state: VelaProgressState.transfer(
                                    receivedBytes: job.progress.bytesCompleted,
                                    totalBytes: job.progress.totalBytes
                                ),
                                verbatimLabel: job.appName
                            )

                            Spacer(minLength: 8)

                            if activeCount > 1 {
                                Text(
                                    "\(activeCount) active",
                                    comment: "Compact badge inside the floating Activity pill showing total active job count."
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.secondaryForeground)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(palette.subtleFill, in: Capsule(style: .continuous))
                            }

                            Image(systemName: "chevron.up")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.secondaryForeground)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                    Text(
                        "Activity: \(job.appName), \(activeCount) active",
                        comment: "VoiceOver label for the floating Activity progress pill — first variable is app name, second is active task count."
                    )
                )
                .accessibilityHint(
                    Text(
                        "Opens the Activity queue.",
                        comment: "VoiceOver hint for tapping the floating Activity pill."
                    )
                )
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: shouldDisplay)
    }
}
