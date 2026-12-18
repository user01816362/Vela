import Foundation

public enum JobStage: String, Sendable, Codable, Hashable, CaseIterable {
    case queued
    case downloading
    case verifying
    case preparing
    case signing
    case sendingToDevice
    case checkingInstallation
    case backingUp
    case restoringData
    case completed
    case restoreIncomplete
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .restoreIncomplete, .failed, .cancelled:
            return true
        case .queued, .downloading, .verifying, .preparing, .signing,
             .sendingToDevice, .checkingInstallation, .backingUp, .restoringData:
            return false
        }
    }

    /// Cancellation is never promised once device installation reconciliation begins
    /// or after a job reaches a terminal state.
    public var allowsCancellation: Bool {
        switch self {
        case .queued, .downloading, .verifying, .preparing, .signing,
             .sendingToDevice, .backingUp, .restoringData:
            return true
        case .checkingInstallation, .completed, .restoreIncomplete, .failed, .cancelled:
            return false
        }
    }
}

public enum JobWaitReason: Sendable, Codable, Hashable {
    case queuePosition(Int)
    case waitingForSlot(holderName: String, holderJobID: UUID?)
    case waitingForAppIDs(needed: Int, available: Int)
    case waitingForNetwork
    case waitingForKey
    case waitingForReconciliation
    case none
}

public struct JobProgressSnapshot: Sendable, Codable, Hashable {
    public var bytesCompleted: Int64
    public var totalBytes: Int64?
    public var fraction: Double?

    public init(
        bytesCompleted: Int64 = 0,
        totalBytes: Int64? = nil,
        fraction: Double? = nil
    ) {
        let safeCompleted = max(0, bytesCompleted)
        self.bytesCompleted = safeCompleted
        if let totalBytes, totalBytes > 0 {
            self.totalBytes = totalBytes
            if let explicitFraction = fraction {
                self.fraction = min(1.0, max(0.0, explicitFraction))
            } else {
                self.fraction = min(1.0, max(0.0, Double(safeCompleted) / Double(totalBytes)))
            }
        } else {
            // Unknown total bytes must remain indeterminate — never invent a percentage.
            self.totalBytes = nil
            self.fraction = nil
        }
    }

    public var isIndeterminate: Bool {
        totalBytes == nil || fraction == nil
    }

    public static func indeterminate(bytesCompleted: Int64 = 0) -> JobProgressSnapshot {
        JobProgressSnapshot(bytesCompleted: bytesCompleted, totalBytes: nil, fraction: nil)
    }

    public static func determinate(bytesCompleted: Int64, totalBytes: Int64) -> JobProgressSnapshot {
        JobProgressSnapshot(bytesCompleted: bytesCompleted, totalBytes: totalBytes)
    }
}

public struct JobRecord: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public var appID: UUID?
    public var bundleIdentifier: String
    public var appName: String
    public var outcome: IntendedOutcome
    public var stage: JobStage
    public var waitReason: JobWaitReason
    public var accountID: String?
    public var teamID: String?
    public var artifactDigest: String?
    public var progress: JobProgressSnapshot
    public var isCancellable: Bool
    public var startedAt: Date
    public var updatedAt: Date
    public var errorSummary: String?
    public var errorCategory: VelaErrorCategory?
    public var canRetryRestoreOnly: Bool
    public var reservesDeviceSlot: Bool

    public init(
        id: UUID = UUID(),
        appID: UUID? = nil,
        bundleIdentifier: String,
        appName: String,
        outcome: IntendedOutcome,
        stage: JobStage = .queued,
        waitReason: JobWaitReason = .none,
        accountID: String? = nil,
        teamID: String? = nil,
        artifactDigest: String? = nil,
        progress: JobProgressSnapshot = JobProgressSnapshot(),
        isCancellable: Bool = true,
        startedAt: Date = Date(),
        updatedAt: Date = Date(),
        errorSummary: String? = nil,
        errorCategory: VelaErrorCategory? = nil,
        canRetryRestoreOnly: Bool = false,
        reservesDeviceSlot: Bool = false
    ) {
        self.id = id
        self.appID = appID
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.outcome = outcome
        self.stage = stage
        self.waitReason = waitReason
        self.accountID = accountID
        self.teamID = teamID
        self.artifactDigest = artifactDigest
        self.progress = progress
        self.isCancellable = stage.allowsCancellation ? isCancellable : false
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.errorSummary = errorSummary
        self.errorCategory = errorCategory
        self.canRetryRestoreOnly = stage == .restoreIncomplete ? true : canRetryRestoreOnly
        self.reservesDeviceSlot = reservesDeviceSlot
    }

    public func transitioning(
        to newStage: JobStage,
        waitReason: JobWaitReason = .none,
        progress: JobProgressSnapshot? = nil,
        error: VelaError? = nil,
        at timestamp: Date = Date()
    ) -> JobRecord {
        var updated = self
        updated.stage = newStage
        updated.waitReason = waitReason
        if let progress {
            updated.progress = progress
        }
        updated.isCancellable = newStage.allowsCancellation
        updated.updatedAt = timestamp
        if let error {
            updated.errorSummary = error.userSummary
            updated.errorCategory = error.category
        } else if !newStage.isTerminal {
            updated.errorSummary = nil
            updated.errorCategory = nil
        }
        if newStage == .restoreIncomplete {
            updated.canRetryRestoreOnly = true
        }
        if newStage == .cancelled || newStage == .completed || newStage == .failed {
            updated.reservesDeviceSlot = false
        }
        return updated
    }
}
