import SwiftUI
import VelaCore
import VelaDesignSystem

/// Activity sheet displaying active, paused, waiting, and recent jobs with an explicit Hide vs Cancel
/// boundary, live download Pause/Resume/Review & Sign, Clear Finished, swipe-to-cancel, and Help handoff.
public struct ActivitySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var highlightedJobID: UUID? = nil
    @State private var statusBannerText: LocalizedStringResource? = nil

    public let coordinator: VelaAppCoordinator
    public let initialJobID: UUID?

    public init(coordinator: VelaAppCoordinator, initialJobID: UUID?) {
        self.coordinator = coordinator
        self.initialJobID = initialJobID
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if let statusBannerText {
                            VelaStatusBanner(
                                statusBannerText,
                                systemImage: "info.circle",
                                tone: .neutral
                            )
                        }

                        if coordinator.activity.jobs.isEmpty {
                            VelaEmptyStateView(
                                "No Active Work",
                                systemImage: "checkmark.circle",
                                description: "Downloads, signing jobs, refreshes, and restore steps appear here while running or awaiting recovery."
                            )
                            .padding(.top, 24)
                        } else {
                            if !coordinator.activity.activeJobs.isEmpty {
                                jobSection(
                                    title: "In Progress",
                                    footer: LocalizedStringResource(
                                        "Hiding keeps active downloads, signing, and checks running in the background.",
                                        comment: "Section footer below In Progress jobs in Activity clarifying that Hide does not cancel active work."
                                    ),
                                    jobs: coordinator.activity.activeJobs,
                                    palette: palette,
                                    scrollProxy: proxy
                                )
                            }

                            if !coordinator.activity.completedOrHistoricalJobs.isEmpty {
                                jobSection(
                                    title: "Recent Activity",
                                    footer: nil,
                                    jobs: coordinator.activity.completedOrHistoricalJobs,
                                    palette: palette,
                                    scrollProxy: proxy
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .background { palette.groupedBackground.ignoresSafeArea() }
                .velaScrollEdgeFade()
                .velaSwipeableListContainer()
                .onAppear {
                    highlightedJobID = initialJobID
                    if let targetID = initialJobID {
                        proxy.scrollTo(targetID, anchor: .center)
                    }
                }
            }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hide") { dismiss() }
                        .accessibilityHint(
                            Text(
                                "Closes the Activity sheet while active work continues in the background.",
                                comment: "VoiceOver hint clarifying that Hide does not cancel active jobs."
                            )
                        )
                }

                if !coordinator.activity.completedOrHistoricalJobs.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear Finished") {
                            coordinator.clearFinishedActivityJobs()
                        }
                    }
                }
            }
        }
    }

    private func jobSection(
        title: LocalizedStringResource,
        footer: LocalizedStringResource?,
        jobs: [JobRecord],
        palette: VelaPalette,
        scrollProxy: ScrollViewProxy
    ) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(jobs) { job in
                    let transferID = coordinator.store.activeTransferIDByJobID[job.id]
                    let transfer = coordinator.activity.transfers.first { $0.id == (transferID ?? job.id) }
                    let isManagedTransfer = transferID != nil || transfer != nil
                    let isPaused = coordinator.store.pausedJobIDs.contains(job.id)
                    let hasDownloadedFile = coordinator.store.downloadedFileURLByJobID[job.id] != nil
                    let libraryRecord = job.appID.flatMap { coordinator.library.record(id: $0) }
                    let iconImage = libraryRecord.flatMap {
                        AppIconCache.shared.image(
                            forRelativePath: $0.iconRelativePath,
                            rootDirectory: coordinator.fileStore.rootDirectory
                        )
                    }

                    ActivityJobRow(
                        job: job,
                        iconImage: iconImage,
                        iconAccentHex: libraryRecord?.iconAccentHex,
                        isHighlighted: highlightedJobID == job.id,
                        isPausedDownload: isPaused,
                        hasServerResumeData: transfer?.hasServerResumeData ?? false,
                        canPauseDownload: isManagedTransfer,
                        hasDownloadedPackageForReview: hasDownloadedFile,
                        onPause: { Task { await coordinator.pauseDownload(jobID: job.id) } },
                        onResume: { Task { await coordinator.resumeDownload(jobID: job.id) } },
                        onReviewAndSign: { Task { await coordinator.reviewDownloadedPackage(jobID: job.id) } },
                        onCancel: { Task { await cancelJob(job) } },
                        onCheckStatus: { Task { await checkInstallationStatus(for: job) } },
                        onRetryRestore: { retryRestoreOnly(for: job) },
                        onOpenApp: {
                            if let appID = job.appID {
                                dismiss()
                                coordinator.router.open(.libraryApp(appID: appID))
                            }
                        },
                        onSelectHolderJob: { holderID in
                            if let holderID {
                                highlightedJobID = holderID
                                scrollProxy.scrollTo(holderID, anchor: .center)
                            } else {
                                coordinator.router.open(.fullCapacity(forJobID: job.id))
                            }
                        },
                        onExplain: { coordinator.openContextualHelp(appID: job.appID, jobID: job.id) },
                        onSupportReport: { coordinator.buildSupportReport(for: job.id) }
                    )
                    .id(job.id)
                }
            }
        } header: {
            Text(title)
                .font(.headline)
                .foregroundStyle(palette.primaryForeground)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
        } footer: {
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
            }
        }
    }

    private func cancelJob(_ job: JobRecord) async {
        guard job.isCancellable, job.stage.allowsCancellation else {
            statusBannerText = LocalizedStringResource(
                "This job has already been handed off and cannot be safely cancelled.",
                comment: "Notice shown when a non-cancellable job cannot be stopped."
            )
            return
        }
        if coordinator.store.activeTransferIDByJobID[job.id] != nil {
            await coordinator.cancelDownload(jobID: job.id)
            return
        }
        let cancelled = job.transitioning(to: .cancelled)
        coordinator.activity.upsertJob(cancelled)
        _ = await coordinator.capacityPlanner.releaseReservation(for: job.id)
        coordinator.activity.capacitySummary = await coordinator.capacityPlanner.currentSummary()
        _ = try? await coordinator.transferQueue.cancelTransfer(job.id)
        coordinator.refreshLibraryBanner()
    }

    private func checkInstallationStatus(for job: JobRecord) async {
        let updated = job.transitioning(
            to: .checkingInstallation,
            waitReason: .waitingForReconciliation
        )
        coordinator.activity.upsertJob(updated)
        statusBannerText = LocalizedStringResource(
            "Reconciling installation state for \(job.appName). No duplicate job was queued.",
            comment: "Status banner shown after tapping Check Status on an unconfirmed install."
        )
    }

    private func retryRestoreOnly(for job: JobRecord) {
        let retrying = job.transitioning(
            to: .restoringData,
            waitReason: .none
        )
        coordinator.activity.upsertJob(retrying)
        coordinator.refreshLibraryBanner()
        statusBannerText = LocalizedStringResource(
            "Retrying data restore for \(job.appName) without reinstalling the app.",
            comment: "Status banner confirming Retry Restore does not reinstall the app."
        )
    }
}
