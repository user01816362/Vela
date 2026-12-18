import Foundation

public struct GuestInstalledVersion: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public let appID: UUID
    public let marketingVersion: String
    public let buildNumber: String?
    public let binaryRelativePath: String
    public let sha256Digest: String
    public var isActiveVersion: Bool
    public let installedAt: Date

    public init(
        id: UUID = UUID(),
        appID: UUID,
        marketingVersion: String,
        buildNumber: String? = nil,
        binaryRelativePath: String,
        sha256Digest: String,
        isActiveVersion: Bool = false,
        installedAt: Date = Date()
    ) {
        self.id = id
        self.appID = appID
        self.marketingVersion = marketingVersion
        self.buildNumber = buildNumber?.isEmpty == true ? nil : buildNumber
        self.binaryRelativePath = binaryRelativePath
        self.sha256Digest = sha256Digest.lowercased()
        self.isActiveVersion = isActiveVersion
        self.installedAt = installedAt
    }

    public var displayVersion: String {
        if let buildNumber, !buildNumber.isEmpty {
            return "\(marketingVersion) (\(buildNumber))"
        }
        return marketingVersion
    }
}

public struct GuestDataCheckpoint: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public let appID: UUID
    public let containerID: UUID
    public let sourceVersionDisplay: String
    public let targetVersionDisplay: String
    public let checkpointRelativePath: String
    public let byteCount: Int64
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        appID: UUID,
        containerID: UUID,
        sourceVersionDisplay: String,
        targetVersionDisplay: String,
        checkpointRelativePath: String,
        byteCount: Int64,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.appID = appID
        self.containerID = containerID
        self.sourceVersionDisplay = sourceVersionDisplay
        self.targetVersionDisplay = targetVersionDisplay
        self.checkpointRelativePath = checkpointRelativePath
        self.byteCount = max(0, byteCount)
        self.createdAt = createdAt
    }
}

public struct VersionDeletionReport: Sendable, Codable, Hashable {
    public let deletedVersionID: UUID
    public let versionDisplay: String
    /// Deleting an installed app version NEVER deletes container data.
    public let containerDataPreserved: Bool
    public let remainingVersionCount: Int

    public init(
        deletedVersionID: UUID,
        versionDisplay: String,
        containerDataPreserved: Bool = true,
        remainingVersionCount: Int
    ) {
        self.deletedVersionID = deletedVersionID
        self.versionDisplay = versionDisplay
        self.containerDataPreserved = containerDataPreserved
        self.remainingVersionCount = remainingVersionCount
    }
}

public struct DowngradePreparation: Sendable, Codable, Hashable {
    public let checkpoint: GuestDataCheckpoint
    public let previousVersionID: UUID
    public let targetVersionID: UUID
    public let isReversible: Bool

    public init(
        checkpoint: GuestDataCheckpoint,
        previousVersionID: UUID,
        targetVersionID: UUID,
        isReversible: Bool = true
    ) {
        self.checkpoint = checkpoint
        self.previousVersionID = previousVersionID
        self.targetVersionID = targetVersionID
        self.isReversible = isReversible
    }
}

public struct UnlinkedDataCandidate: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public let folderRelativePath: String
    public let folderDisplayName: String
    public let sizeBytes: Int64
    public let lastModifiedAt: Date
    public let candidateAppBundleID: String?
    public let candidateAppName: String?
    public let evidenceDescription: String
    public let isExternalProvider: Bool

    public init(
        id: UUID = UUID(),
        folderRelativePath: String,
        folderDisplayName: String,
        sizeBytes: Int64,
        lastModifiedAt: Date,
        candidateAppBundleID: String? = nil,
        candidateAppName: String? = nil,
        evidenceDescription: String,
        isExternalProvider: Bool = false
    ) {
        self.id = id
        self.folderRelativePath = folderRelativePath
        self.folderDisplayName = folderDisplayName
        self.sizeBytes = max(0, sizeBytes)
        self.lastModifiedAt = lastModifiedAt
        self.candidateAppBundleID = candidateAppBundleID
        self.candidateAppName = candidateAppName
        self.evidenceDescription = evidenceDescription
        self.isExternalProvider = isExternalProvider
    }
}

public enum UnlinkedDataRecoveryOutcome: Sendable, Codable, Hashable {
    case stagedForRecovery(
        candidateID: UUID,
        stagedRelativePath: String,
        preservedOriginalCopy: Bool
    )
    case preservedBothCopiesOnConflict(
        candidateID: UUID,
        existingDestinationPath: String,
        reason: String
    )
    case deferredProviderOffline(
        candidateID: UUID,
        reason: String
    )
}

public struct CacheCleanupItem: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public let containerName: String
    public let recoverableBytes: Int64
    public let isActiveSession: Bool
    public let isExternalFolderAccessible: Bool
    public let isHiddenApp: Bool

    public init(
        id: UUID,
        containerName: String,
        recoverableBytes: Int64,
        isActiveSession: Bool = false,
        isExternalFolderAccessible: Bool = true,
        isHiddenApp: Bool = false
    ) {
        self.id = id
        self.containerName = containerName
        self.recoverableBytes = max(0, recoverableBytes)
        self.isActiveSession = isActiveSession
        self.isExternalFolderAccessible = isExternalFolderAccessible
        self.isHiddenApp = isHiddenApp
    }
}

public struct CacheCleanupPreview: Sendable, Codable, Hashable {
    public let eligibleItems: [CacheCleanupItem]
    public let skippedActiveSessions: [CacheCleanupItem]
    public let unavailableExternalFolders: [CacheCleanupItem]
    public let totalRecoverableBytes: Int64
    public let autoCleanEnabled: Bool

    public init(
        eligibleItems: [CacheCleanupItem],
        skippedActiveSessions: [CacheCleanupItem],
        unavailableExternalFolders: [CacheCleanupItem],
        totalRecoverableBytes: Int64,
        autoCleanEnabled: Bool
    ) {
        self.eligibleItems = eligibleItems
        self.skippedActiveSessions = skippedActiveSessions
        self.unavailableExternalFolders = unavailableExternalFolders
        self.totalRecoverableBytes = max(0, totalRecoverableBytes)
        self.autoCleanEnabled = autoCleanEnabled
    }
}

public struct CacheCleanupReport: Sendable, Codable, Hashable {
    public let cleanedCount: Int
    public let unavailableCount: Int
    public let skippedActiveCount: Int
    public let reclaimedBytes: Int64
    public let wasCancelled: Bool
    public let preservedDocumentsAndSignIns: Bool
    public let preservedVersionCheckpoints: Bool

    public init(
        cleanedCount: Int,
        unavailableCount: Int,
        skippedActiveCount: Int,
        reclaimedBytes: Int64,
        wasCancelled: Bool = false,
        preservedDocumentsAndSignIns: Bool = true,
        preservedVersionCheckpoints: Bool = true
    ) {
        self.cleanedCount = max(0, cleanedCount)
        self.unavailableCount = max(0, unavailableCount)
        self.skippedActiveCount = max(0, skippedActiveCount)
        self.reclaimedBytes = max(0, reclaimedBytes)
        self.wasCancelled = wasCancelled
        self.preservedDocumentsAndSignIns = preservedDocumentsAndSignIns
        self.preservedVersionCheckpoints = preservedVersionCheckpoints
    }

    /// Honest partial outcome report (e.g. `"2 cleaned, 1 unavailable"`), never falsely claiming full success.
    public var summaryText: String {
        var segments: [String] = ["\(cleanedCount) cleaned"]
        if unavailableCount > 0 {
            segments.append("\(unavailableCount) unavailable")
        }
        if skippedActiveCount > 0 {
            segments.append("\(skippedActiveCount) skipped (in use)")
        }
        if wasCancelled {
            segments.append("cancelled")
        }
        return segments.joined(separator: ", ")
    }
}
