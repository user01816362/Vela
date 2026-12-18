import Foundation
import VelaCore

/// Plans data-preserving device slot swaps while strictly protecting Vela itself,
/// requiring verified recoverable backup support, and producing honest interrupted-swap recovery.
public struct ManagedSwapPlanner: Sendable {
    private static let minimumHeadroomBytes: Int64 = 100 * 1024 * 1024

    public init() {}

    /// Evaluates swap candidates, strictly excluding Vela host (`isHostApp == true`).
    public func evaluateCandidates(
        installedApps: [AppRecord],
        backupSupportByAppID: [UUID: BackupSupportStatus],
        availableDiskBytes: Int64? = nil
    ) -> [SwapCandidateAssessment] {
        installedApps
            .filter { $0.copyKind == .installedOnDevice && !$0.isHostApp }
            .map { app in
                let support = backupSupportByAppID[app.id] ?? .unverified(
                    reason: "Recoverable app data backup has not been verified for \(app.displayName)."
                )
                let estimatedBytes = app.version.sizeBytes.map { $0 * 2 }
                let (eligible, reason) = evaluateEligibility(
                    app: app,
                    support: support,
                    estimatedBytes: estimatedBytes,
                    availableDiskBytes: availableDiskBytes
                )
                return SwapCandidateAssessment(
                    appID: app.id,
                    bundleIdentifier: app.bundleIdentifier,
                    displayName: app.displayName,
                    versionDisplay: app.version.formattedDisplayVersion,
                    lastVerifiedBackupDate: app.lastVerifiedDate,
                    estimatedSpaceBytes: estimatedBytes,
                    isEligible: eligible,
                    ineligibilityReason: reason
                )
            }
    }

    public func buildPlan(
        outgoing: AppRecord,
        incomingName: String,
        incomingBundleID: String,
        backupSupport: BackupSupportStatus,
        availableDiskBytes: Int64? = nil
    ) -> ManagedSwapPlan {
        if outgoing.isHostApp {
            return ManagedSwapPlan(
                outgoingApp: outgoing,
                incomingAppName: incomingName,
                incomingBundleID: incomingBundleID,
                canSafelySwap: false,
                disabledReason: "Vela cannot remove itself to free a device slot.",
                steps: [],
                orderedPreviewSummary: "Swap unavailable for Vela itself",
                requiresHelperDisclosure: nil,
                excludedDataDisclosures: []
            )
        }

        let estimatedBytes = outgoing.version.sizeBytes.map { $0 * 2 }
        let (eligible, ineligibleReason) = evaluateEligibility(
            app: outgoing,
            support: backupSupport,
            estimatedBytes: estimatedBytes,
            availableDiskBytes: availableDiskBytes
        )

        guard eligible, case .verifiedRecoverable(let requiresHelper, let excludedData) = backupSupport else {
            return ManagedSwapPlan(
                outgoingApp: outgoing,
                incomingAppName: incomingName,
                incomingBundleID: incomingBundleID,
                canSafelySwap: false,
                disabledReason: ineligibleReason ?? "Managed swap is disabled until recoverable backup is verified.",
                steps: [],
                orderedPreviewSummary: "Managed swap unavailable",
                requiresHelperDisclosure: nil,
                excludedDataDisclosures: []
            )
        }

        let steps = [
            SwapStepPreview(
                order: 1,
                title: "Back up \(outgoing.displayName)",
                detail: "Save and verify \(outgoing.displayName)'s package and recoverable data before any removal.",
                isDestructive: false,
                isReversible: true
            ),
            SwapStepPreview(
                order: 2,
                title: "Remove \(outgoing.displayName)",
                detail: "Remove \(outgoing.displayName) from this device to free its active slot. Does not create new App IDs.",
                isDestructive: true,
                isReversible: true
            ),
            SwapStepPreview(
                order: 3,
                title: "Install \(incomingName)",
                detail: "Sign and install \(incomingName) into the freed device slot.",
                isDestructive: false,
                isReversible: true
            ),
        ]

        let helperNote: String? = requiresHelper
            ? "This backup path temporarily installs a helper app to copy and restore app data."
            : nil

        return ManagedSwapPlan(
            outgoingApp: outgoing,
            incomingAppName: incomingName,
            incomingBundleID: incomingBundleID,
            canSafelySwap: true,
            disabledReason: nil,
            steps: steps,
            orderedPreviewSummary: "Back up \(outgoing.displayName) → Remove \(outgoing.displayName) → Install \(incomingName)",
            requiresHelperDisclosure: helperNote,
            excludedDataDisclosures: excludedData
        )
    }

    /// Reconciles device state after an interrupted swap.
    /// Never claims an automatic rollback that did not run.
    public func evaluateInterruptedRecovery(
        record: InterruptedSwapRecord,
        outgoingArchiveExists: Bool,
        backupVerified: Bool,
        deviceHasOutgoingInstalled: Bool,
        deviceHasIncomingInstalled: Bool
    ) -> InterruptedSwapRecord {
        let canRestore = !deviceHasOutgoingInstalled && outgoingArchiveExists && backupVerified
        let canRetry = !deviceHasIncomingInstalled && !deviceHasOutgoingInstalled
        let banner: String
        if record.stage == .failedAfterRemoval || (!deviceHasOutgoingInstalled && !deviceHasIncomingInstalled) {
            banner = "\(record.outgoingAppName) backup saved · \(record.incomingAppName) installation failed"
        } else if deviceHasOutgoingInstalled {
            banner = "\(record.outgoingAppName) is still installed · \(record.incomingAppName) was not installed"
        } else {
            banner = "\(record.incomingAppName) installation requires status check"
        }

        return InterruptedSwapRecord(
            jobID: record.jobID,
            outgoingAppName: record.outgoingAppName,
            outgoingBundleID: record.outgoingBundleID,
            outgoingArtifactDigest: record.outgoingArtifactDigest,
            outgoingTeamID: record.outgoingTeamID,
            backupSnapshotID: record.backupSnapshotID,
            backupInventoryHashes: record.backupInventoryHashes,
            incomingAppName: record.incomingAppName,
            stage: record.stage,
            deviceReconciled: true,
            failureSummary: record.failureSummary,
            canRestoreOutgoing: canRestore,
            canRetryIncoming: canRetry,
            statusBanner: banner
        )
    }

    private func evaluateEligibility(
        app: AppRecord,
        support: BackupSupportStatus,
        estimatedBytes: Int64?,
        availableDiskBytes: Int64?
    ) -> (Bool, String?) {
        switch support {
        case .unverified(let reason):
            return (false, reason)
        case .unavailable(let reason):
            return (false, reason)
        case .verifiedRecoverable:
            if app.archiveRelativePath == nil {
                return (false, "Original package for \(app.displayName) is unavailable; restore cannot be guaranteed.")
            }
            if let available = availableDiskBytes, let needed = estimatedBytes {
                let required = needed + Self.minimumHeadroomBytes
                if available < required {
                    return (false, "Insufficient free storage to back up \(app.displayName) safely.")
                }
            }
            return (true, nil)
        }
    }
}
