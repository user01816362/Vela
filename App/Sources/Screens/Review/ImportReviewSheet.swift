import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaGuests
import VelaSigning

struct ImportReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.locale) private var locale

    @State private var isAdvancedExpanded = false
    @State private var activeJobID: UUID?
    @State private var isCommitting = false
    @State private var verificationResultNote: LocalizedStringResource?

    let coordinator: VelaAppCoordinator
    let stagingID: UUID

    var body: some View {
        NavigationStack {
            Group {
                if let staged = coordinator.activity.stagedImports[stagingID] {
                    reviewContent(for: staged)
                } else {
                    VelaEmptyStateView(
                        "Package no longer staged",
                        systemImage: "doc.zipper",
                        description: "Import the IPA again from Library or Store to review signing options."
                    )
                }
            }
            .navigationTitle("Review App")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func reviewContent(for staged: StagedImportContext) -> some View {
        let report = staged.packageReport
        let displayName = staged.customization.customDisplayName ?? report.displayName
        let effectiveBundleID = staged.customization.customBundleIdentifier ?? report.bundleIdentifier
        let selectedOutcome = staged.selectedOutcome
        let readiness = staged.readinessByOutcome[selectedOutcome]
        let activeJob = activeJobID.flatMap { coordinator.activity.job(id: $0) }
        let summary = coordinator.activity.capacitySummary
        let extensionDescriptors = makeExtensionDescriptors(for: staged)
        let appIDCost = coordinator.capacityPlanner.recomputeAppIDCost(
            mainBundleID: effectiveBundleID,
            selectedExtensions: extensionDescriptors,
            existingAppIDs: [],
            quota: summary.appIDQuota
        )

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ImportIdentityHeader(
                    displayName: displayName,
                    bundleIdentifier: effectiveBundleID,
                    versionText: versionDisplay(for: report),
                    compressedBytes: report.compressedFileBytes,
                    minimumOS: report.minimumOSVersion,
                    architectures: report.machOInspection.architectures,
                    isFairPlayEncrypted: report.isFairPlayEncrypted,
                    locale: locale
                )

                ImportDecisionCard(
                    appName: displayName,
                    selectedOutcome: selectedOutcome,
                    recommendedOutcome: staged.recommendedOutcome,
                    readiness: readiness,
                    summary: summary,
                    appIDCost: appIDCost,
                    activeJob: activeJob,
                    isCommitting: isCommitting,
                    onSelectOutcome: { updateSelectedOutcome($0, for: staged) },
                    onPrimaryCommit: { commitOutcome(for: staged, readiness: readiness) },
                    onManageSlots: { coordinator.router.open(.fullCapacity(forJobID: activeJob?.id)) },
                    onOpenRoute: { coordinator.router.open($0, preferInspector: horizontalSizeClass != .compact) },
                    onExplain: {
                        coordinator.openContextualHelp(appID: nil, jobID: activeJob?.id, preferInspector: horizontalSizeClass != .compact)
                    }
                )

                if let activeJob {
                    ImportLiveJobCard(
                        job: activeJob,
                        verificationNote: verificationResultNote,
                        onCancel: { cancelJob(activeJob) },
                        onRetryRecovery: { retryRecovery(for: activeJob) },
                        onOpenActivity: { coordinator.router.open(.job(jobID: activeJob.id, accountScope: activeJob.accountID)) },
                        onExplain: {
                            coordinator.openContextualHelp(appID: activeJob.appID, jobID: activeJob.id, preferInspector: horizontalSizeClass != .compact)
                        }
                    )
                }

                VelaGroupedCard {
                    DisclosureGroup("Advanced", isExpanded: $isAdvancedExpanded) {
                        VStack(alignment: .leading, spacing: 10) {
                            AdaptiveDetailRow("Bundle Identifier", technicalValue: effectiveBundleID)
                            AdaptiveDetailRow(
                                "Extensions Included",
                                verbatimValue: extensionDescriptors.filter(\.isSelected).count.formatted()
                            )
                            AdaptiveDetailRow("SHA-256 Digest", technicalValue: String(report.sha256Digest.prefix(24)))

                            if staged.customization.hasModifications {
                                VelaStatusTag("Custom signing options active", tone: .attention)
                            }

                            NavigationLink {
                                ReviewOptionsSheet(
                                    coordinator: coordinator,
                                    appID: stagingID,
                                    isEmbeddedInNavigationStack: true
                                )
                            } label: {
                                Label("Edit Identity & Extensions", systemImage: "slider.horizontal.3")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.top, 8)
                    }
                }
            }
            .padding()
        }
    }

    private func versionDisplay(for report: IPAPackageReport) -> String {
        if let build = report.buildNumber, !build.isEmpty {
            return "\(report.marketingVersion) (\(build))"
        }
        return report.marketingVersion
    }

    private func makeExtensionDescriptors(for staged: StagedImportContext) -> [ExtensionDescriptor] {
        staged.packageReport.embeddedExtensionBundleIDs.map { extID in
            let name = extID.split(separator: ".").last.map(String.init) ?? extID
            return ExtensionDescriptor(
                bundleIdentifier: extID,
                displayName: name,
                isOptional: true,
                isSelected: !staged.customization.removedExtensionBundleIDs.contains(extID),
                lostFunctionalityIfRemoved: "Disables \(name) when excluded."
            )
        }
    }

    private func updateSelectedOutcome(_ outcome: IntendedOutcome, for staged: StagedImportContext) {
        var updated = staged
        updated.selectedOutcome = outcome
        coordinator.activity.stageImport(updated)
    }

    private func commitOutcome(for staged: StagedImportContext, readiness: SigningReadinessReport?) {
        guard !isCommitting else { return }

        let report = staged.packageReport
        let displayName = staged.customization.customDisplayName ?? report.displayName
        let bundleID = staged.customization.customBundleIdentifier ?? report.bundleIdentifier

        if staged.selectedOutcome == .installOnDevice,
           coordinator.activity.capacitySummary.remainingKnownSlots == 0 {
            coordinator.router.open(.fullCapacity(forJobID: activeJobID))
            return
        }

        if let firstRoute = readiness?.blockers.first?.routeTarget {
            coordinator.router.open(firstRoute, preferInspector: horizontalSizeClass != .compact)
            return
        }

        isCommitting = true
        let jobID = activeJobID ?? UUID()
        activeJobID = jobID

        var job = JobRecord(
            id: jobID,
            bundleIdentifier: bundleID,
            appName: displayName,
            outcome: staged.selectedOutcome,
            stage: .preparing,
            teamID: coordinator.signingIdentities.first?.teamID,
            artifactDigest: report.sha256Digest,
            progress: .determinate(bytesCompleted: report.compressedFileBytes, totalBytes: report.compressedFileBytes),
            reservesDeviceSlot: staged.selectedOutcome == .installOnDevice
        )
        coordinator.activity.upsertJob(job)

        Task {
            defer { isCommitting = false }

            if staged.selectedOutcome == .installOnDevice {
                let reservation = await coordinator.capacityPlanner.reserveSlot(
                    for: jobID,
                    appName: displayName,
                    bundleIdentifier: bundleID,
                    teamID: coordinator.signingIdentities.first?.teamID ?? "",
                    requiredNewAppIDs: max(0, readiness?.appIDCost ?? 1)
                )
                coordinator.activity.capacitySummary = await coordinator.capacityPlanner.currentSummary()
                switch reservation {
                case .blockedFull(_, _, _, let holders, let blockerJobID):
                    let blocked = job.transitioning(
                        to: .queued,
                        waitReason: .waitingForSlot(holderName: holders.first ?? "Installed App", holderJobID: blockerJobID)
                    )
                    coordinator.activity.upsertJob(blocked)
                    coordinator.router.open(.fullCapacity(forJobID: jobID))
                    return
                case .blockedAppIDs(let needed, let available, _):
                    let blocked = job.transitioning(
                        to: .queued,
                        waitReason: .waitingForAppIDs(needed: needed, available: available)
                    )
                    coordinator.activity.upsertJob(blocked)
                    return
                case .reserved:
                    break
                }
            }

            let archiveRelativePath = "Library/Archives/\(report.sha256Digest).ipa"
            do {
                let sourceURL = staged.fileURL
                let fileStore = coordinator.fileStore
                try await Task.detached(priority: .userInitiated) {
                    let accessed = sourceURL.startAccessingSecurityScopedResource()
                    defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
                    let bytes = try Data(contentsOf: sourceURL, options: [.mappedIfSafe])
                    try await fileStore.saveRawData(bytes, to: archiveRelativePath)
                }.value
            } catch {
                let failure = VelaError(
                    category: .archiveUnsafe,
                    stage: "import_copy",
                    userSummary: "Vela could not save a local copy of this package.",
                    correctiveAction: "Verify free space and re-select the IPA from Files.",
                    technicalCode: "IMPORT_ARCHIVE_COPY_FAILED",
                    isRetryable: true
                )
                coordinator.activity.upsertJob(job.transitioning(to: .failed, error: failure))
                _ = await coordinator.capacityPlanner.releaseReservation(for: jobID)
                coordinator.activity.capacitySummary = await coordinator.capacityPlanner.currentSummary()
                verificationResultNote = "Vela could not save a local copy of this package. Your original IPA was not modified."
                coordinator.refreshLibraryBanner()
                return
            }

            let copyKind: AppCopyKind = staged.selectedOutcome == .runInVela ? .guestInVela : .savedFile
            let record = AppRecord(
                bundleIdentifier: bundleID,
                displayName: displayName,
                copyKind: copyKind,
                version: AppVersionDescriptor(
                    marketingVersion: report.marketingVersion,
                    buildNumber: report.buildNumber,
                    minimumOSVersion: report.minimumOSVersion,
                    sizeBytes: report.compressedFileBytes,
                    sha256Digest: report.sha256Digest
                ),
                origin: AppOriginProvenance(kind: .filesImport),
                signingTeamID: coordinator.signingIdentities.first?.teamID,
                signingCertificateFingerprint: coordinator.signingIdentities.first?.fingerprintSHA256,
                archiveRelativePath: archiveRelativePath,
                embeddedExtensionBundleIDs: report.embeddedExtensionBundleIDs.filter {
                    !staged.customization.removedExtensionBundleIDs.contains($0)
                },
                isFairPlayEncrypted: report.isFairPlayEncrypted
            )
            coordinator.library.upsert(record)
            job.appID = record.id

            let hasIdentity = !coordinator.signingIdentities.isEmpty
            if staged.selectedOutcome == .installOnDevice {
                coordinator.activity.upsertJob(
                    job.transitioning(
                        to: .queued,
                        waitReason: hasIdentity ? .waitingForReconciliation : .waitingForKey
                    )
                )
                verificationResultNote = "Package validated and saved locally. Device installation requires a verified signing identity and hardware installer route before handoff."
            } else if staged.selectedOutcome == .runInVela {
                _ = await coordinator.guestContainers.ensureDefaultContainer(for: record.id)
                _ = await coordinator.guestVersions.registerVersion(
                    GuestInstalledVersion(
                        appID: record.id,
                        marketingVersion: report.marketingVersion,
                        buildNumber: report.buildNumber,
                        binaryRelativePath: archiveRelativePath,
                        sha256Digest: report.sha256Digest,
                        isActiveVersion: true
                    )
                )
                coordinator.library.activeContainerNameByAppID[record.id] = GuestContainerStore.defaultInitialContainerName
                coordinator.activity.upsertJob(job.transitioning(to: .completed))
                verificationResultNote = "Package validated and saved to Vela with a Personal data container. Launch compatibility is verified separately when opened."
            } else {
                coordinator.activity.upsertJob(
                    job.transitioning(
                        to: .queued,
                        waitReason: hasIdentity ? .none : .waitingForKey
                    )
                )
                verificationResultNote = "Package validated and saved locally. Signing and export require a verified signing backend and identity before a signed IPA is produced. Your original IPA remains untouched."
            }
            coordinator.refreshLibraryBanner()
        }
    }

    private func cancelJob(_ job: JobRecord) {
        guard job.isCancellable else { return }
        coordinator.activity.upsertJob(job.transitioning(to: .cancelled))
        Task {
            _ = await coordinator.capacityPlanner.releaseReservation(for: job.id)
            coordinator.activity.capacitySummary = await coordinator.capacityPlanner.currentSummary()
        }
    }

    private func retryRecovery(for job: JobRecord) {
        if job.stage == .restoreIncomplete {
            coordinator.activity.upsertJob(job.transitioning(to: .restoringData))
            return
        }
        coordinator.router.open(.job(jobID: job.id, accountScope: job.accountID))
    }
}
