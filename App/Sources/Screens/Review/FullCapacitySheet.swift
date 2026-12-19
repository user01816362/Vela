import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning

struct FullCapacitySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale

    @State private var selectedPlan: ManagedSwapPlan?
    @State private var swapStatusMessage: LocalizedStringResource?

    let coordinator: VelaAppCoordinator
    let blockedJobID: UUID?

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let summary = coordinator.activity.capacitySummary
        let blockedJob = blockedJobID.flatMap { coordinator.activity.job(id: $0) }
        let incomingName = blockedJob?.appName ?? ""
        let incomingBundleID = blockedJob?.bundleIdentifier ?? "app.vela.incoming"
        let candidates = evaluateCandidates()
        let hostApp = coordinator.library.records.first {
            $0.copyKind == .installedOnDevice && $0.isHostApp
        }

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    CapacitySummaryCard(
                        summary: summary,
                        onOpenReservationJob: { jobID in
                            coordinator.router.open(.job(jobID: jobID, accountScope: nil))
                        },
                        onCancelReservation: { jobID in
                            cancelReservation(jobID)
                        }
                    )

                    NonDestructiveAlternativesCard(
                        incomingName: incomingName,
                        onRunInVela: { switchStagedOutcome(to: .runInVela, bundleID: blockedJob?.bundleIdentifier) },
                        onSignAndExport: { switchStagedOutcome(to: .signAndExport, bundleID: blockedJob?.bundleIdentifier) }
                    )

                    SwapCandidatesCard(
                        hostAppName: hostApp?.displayName ?? "Vela",
                        candidates: candidates,
                        selectedOutgoingID: selectedPlan?.outgoingApp.id,
                        locale: locale,
                        onSelectCandidate: { candidate in
                            buildSwapPlan(
                                for: candidate,
                                incomingName: incomingName,
                                incomingBundleID: incomingBundleID
                            )
                        }
                    )

                    if let plan = selectedPlan {
                        ManagedSwapPreviewCard(
                            plan: plan,
                            statusMessage: swapStatusMessage,
                            onConfirmSwap: { beginManagedSwap(plan) },
                            onCancelPlan: {
                                selectedPlan = nil
                                swapStatusMessage = nil
                            }
                        )
                    }
                }
                .padding(16)
            }
            .background { palette.groupedBackground.ignoresSafeArea() }
            .velaScrollEdgeFade()
            .navigationTitle("Manage Device Slots")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func evaluateCandidates() -> [SwapCandidateAssessment] {
        if !coordinator.activity.swapCandidates.isEmpty {
            return coordinator.activity.swapCandidates
        }
        var backupSupport: [UUID: BackupSupportStatus] = [:]
        let backedUpIDs = Set(coordinator.backupSnapshots.flatMap { $0.apps.map(\.appID) })
        for record in coordinator.library.records where record.copyKind == .installedOnDevice {
            if backedUpIDs.contains(record.id) {
                backupSupport[record.id] = .verifiedRecoverable(
                    requiresHelperApp: false,
                    excludedDataDescriptions: ["Keychain credentials and device pairing records stay excluded."]
                )
            }
        }
        return coordinator.swapPlanner.evaluateCandidates(
            installedApps: coordinator.library.records,
            backupSupportByAppID: backupSupport,
            availableDiskBytes: coordinator.systemHealthSnapshot?.availableDiskBytes
        )
    }

    private func buildSwapPlan(
        for candidate: SwapCandidateAssessment,
        incomingName: String,
        incomingBundleID: String
    ) {
        guard let record = coordinator.library.record(id: candidate.appID) else { return }
        let support: BackupSupportStatus = candidate.isEligible
            ? .verifiedRecoverable(requiresHelperApp: false, excludedDataDescriptions: [])
            : .unverified(
                reason: candidate.ineligibilityReason
                    ?? "Recoverable backup is not proven for this app."
            )

        let plan = coordinator.swapPlanner.buildPlan(
            outgoing: record,
            incomingName: incomingName.isEmpty ? "Selected App" : incomingName,
            incomingBundleID: incomingBundleID,
            backupSupport: support,
            availableDiskBytes: coordinator.systemHealthSnapshot?.availableDiskBytes
        )
        selectedPlan = plan
        coordinator.activity.activeSwapPlan = plan
        swapStatusMessage = nil
    }

    private func beginManagedSwap(_ plan: ManagedSwapPlan) {
        guard plan.canSafelySwap, !plan.outgoingApp.isHostApp else { return }
        let job = JobRecord(
            appID: plan.outgoingApp.id,
            bundleIdentifier: plan.incomingBundleID,
            appName: plan.incomingAppName,
            outcome: .installOnDevice,
            stage: .queued,
            waitReason: .waitingForReconciliation,
            reservesDeviceSlot: false
        )
        coordinator.activity.upsertJob(job)
        swapStatusMessage = LocalizedStringResource(
            "Swap plan staged — verified recoverable backup required before removal.",
            comment: "Honest notice shown when a managed swap plan is staged pending a verified recoverable backup."
        )
    }

    private func cancelReservation(_ jobID: UUID) {
        Task {
            _ = await coordinator.capacityPlanner.releaseReservation(for: jobID)
            if let existing = coordinator.activity.job(id: jobID), existing.isCancellable {
                coordinator.activity.upsertJob(existing.transitioning(to: .cancelled))
            }
            coordinator.activity.capacitySummary = await coordinator.capacityPlanner.currentSummary()
        }
    }

    private func switchStagedOutcome(to outcome: IntendedOutcome, bundleID: String?) {
        let matching = coordinator.activity.stagedImports.values.first { staged in
            if let bundleID {
                return staged.packageReport.bundleIdentifier == bundleID
            }
            return true
        }
        guard var staged = matching else {
            dismiss()
            return
        }
        staged.selectedOutcome = outcome
        coordinator.activity.stageImport(staged)
        coordinator.router.open(.importReview(stagingID: staged.id))
    }
}
