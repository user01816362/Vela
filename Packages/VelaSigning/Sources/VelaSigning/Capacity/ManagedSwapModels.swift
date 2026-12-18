import Foundation
import VelaCore

public enum BackupSupportStatus: Sendable, Codable, Hashable {
    case verifiedRecoverable(requiresHelperApp: Bool, excludedDataDescriptions: [String])
    case unverified(reason: String)
    case unavailable(reason: String)
}

public struct SwapCandidateAssessment: Identifiable, Sendable, Codable, Hashable {
    public var id: UUID { appID }
    public let appID: UUID
    public let bundleIdentifier: String
    public let displayName: String
    public let versionDisplay: String
    public let lastVerifiedBackupDate: Date?
    public let estimatedSpaceBytes: Int64?
    public let isEligible: Bool
    public let ineligibilityReason: String?

    public init(
        appID: UUID,
        bundleIdentifier: String,
        displayName: String,
        versionDisplay: String,
        lastVerifiedBackupDate: Date?,
        estimatedSpaceBytes: Int64?,
        isEligible: Bool,
        ineligibilityReason: String?
    ) {
        self.appID = appID
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.versionDisplay = versionDisplay
        self.lastVerifiedBackupDate = lastVerifiedBackupDate
        self.estimatedSpaceBytes = estimatedSpaceBytes
        self.isEligible = isEligible
        self.ineligibilityReason = ineligibilityReason
    }
}

public struct SwapStepPreview: Sendable, Codable, Hashable {
    public let order: Int
    public let title: String
    public let detail: String
    public let isDestructive: Bool
    public let isReversible: Bool

    public init(
        order: Int,
        title: String,
        detail: String,
        isDestructive: Bool,
        isReversible: Bool
    ) {
        self.order = order
        self.title = title
        self.detail = detail
        self.isDestructive = isDestructive
        self.isReversible = isReversible
    }
}

public struct ManagedSwapPlan: Sendable, Codable, Hashable {
    public let outgoingApp: AppRecord
    public let incomingAppName: String
    public let incomingBundleID: String
    public let canSafelySwap: Bool
    public let disabledReason: String?
    public let steps: [SwapStepPreview]
    public let orderedPreviewSummary: String
    public let requiresHelperDisclosure: String?
    public let excludedDataDisclosures: [String]
    public let freesAppIDRegistration: Bool
    public let nonDestructiveAlternative: String

    public init(
        outgoingApp: AppRecord,
        incomingAppName: String,
        incomingBundleID: String,
        canSafelySwap: Bool,
        disabledReason: String?,
        steps: [SwapStepPreview],
        orderedPreviewSummary: String,
        requiresHelperDisclosure: String?,
        excludedDataDisclosures: [String],
        freesAppIDRegistration: Bool = false,
        nonDestructiveAlternative: String = "Run in Vela or Sign & Export without removing installed apps."
    ) {
        self.outgoingApp = outgoingApp
        self.incomingAppName = incomingAppName
        self.incomingBundleID = incomingBundleID
        self.canSafelySwap = canSafelySwap
        self.disabledReason = disabledReason
        self.steps = steps
        self.orderedPreviewSummary = orderedPreviewSummary
        self.requiresHelperDisclosure = requiresHelperDisclosure
        self.excludedDataDisclosures = excludedDataDisclosures
        self.freesAppIDRegistration = freesAppIDRegistration
        self.nonDestructiveAlternative = nonDestructiveAlternative
    }
}

public enum SwapExecutionStage: String, Sendable, Codable, Hashable, CaseIterable {
    case planned
    case backingUpOutgoing
    case backupVerified
    case removingOutgoing
    case outgoingRemoved
    case installingIncoming
    case completed
    case failedBeforeRemoval
    case failedAfterRemoval
}

public struct InterruptedSwapRecord: Identifiable, Sendable, Codable, Hashable {
    public var id: UUID { jobID }
    public let jobID: UUID
    public let outgoingAppName: String
    public let outgoingBundleID: String
    public let outgoingArtifactDigest: String
    public let outgoingTeamID: String?
    public let backupSnapshotID: UUID
    public let backupInventoryHashes: [String: String]
    public let incomingAppName: String
    public let stage: SwapExecutionStage
    public let deviceReconciled: Bool
    public let failureSummary: String
    public let canRestoreOutgoing: Bool
    public let canRetryIncoming: Bool
    public let statusBanner: String

    public init(
        jobID: UUID,
        outgoingAppName: String,
        outgoingBundleID: String,
        outgoingArtifactDigest: String,
        outgoingTeamID: String?,
        backupSnapshotID: UUID,
        backupInventoryHashes: [String: String],
        incomingAppName: String,
        stage: SwapExecutionStage,
        deviceReconciled: Bool,
        failureSummary: String,
        canRestoreOutgoing: Bool,
        canRetryIncoming: Bool,
        statusBanner: String
    ) {
        self.jobID = jobID
        self.outgoingAppName = outgoingAppName
        self.outgoingBundleID = outgoingBundleID
        self.outgoingArtifactDigest = outgoingArtifactDigest
        self.outgoingTeamID = outgoingTeamID
        self.backupSnapshotID = backupSnapshotID
        self.backupInventoryHashes = backupInventoryHashes
        self.incomingAppName = incomingAppName
        self.stage = stage
        self.deviceReconciled = deviceReconciled
        self.failureSummary = failureSummary
        self.canRestoreOutgoing = canRestoreOutgoing
        self.canRetryIncoming = canRetryIncoming
        self.statusBanner = statusBanner
    }
}
