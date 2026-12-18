import Foundation
import VelaCore

public enum ExternalAppsState: Sendable, Codable, Hashable {
    case verified(Int)
    case unverified
}

public struct ActiveSlotOccupant: Sendable, Codable, Hashable {
    public let bundleIdentifier: String
    public let displayName: String
    public let isHostApp: Bool
    public let teamID: String
    public let signingFingerprint: String?

    public init(
        bundleIdentifier: String,
        displayName: String,
        isHostApp: Bool = false,
        teamID: String,
        signingFingerprint: String? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.isHostApp = isHostApp
        self.teamID = teamID
        self.signingFingerprint = signingFingerprint
    }
}

public struct SlotReservation: Identifiable, Sendable, Codable, Hashable {
    public var id: UUID { jobID }
    public let jobID: UUID
    public let appName: String
    public let bundleIdentifier: String
    public let teamID: String
    public let isSameIdentityUpdate: Bool
    public let slotCost: Int
    public let createdAt: Date

    public init(
        jobID: UUID,
        appName: String,
        bundleIdentifier: String,
        teamID: String,
        isSameIdentityUpdate: Bool,
        slotCost: Int,
        createdAt: Date = Date()
    ) {
        self.jobID = jobID
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.teamID = teamID
        self.isSameIdentityUpdate = isSameIdentityUpdate
        self.slotCost = slotCost
        self.createdAt = createdAt
    }
}

public enum SlotReservationResult: Sendable, Codable, Hashable {
    case reserved(SlotReservation)
    case blockedFull(activeCount: Int, reservedCount: Int, maxSlots: Int, holders: [String], firstBlockerJobID: UUID?)
    case blockedAppIDs(needed: Int, available: Int, nextReleaseDate: Date?)
}

public struct RegisteredAppID: Sendable, Codable, Hashable {
    public let identifier: String
    public let bundleIdentifier: String
    public let name: String
    public let expiresAt: Date?
    public let isWildcard: Bool

    public init(
        identifier: String,
        bundleIdentifier: String,
        name: String,
        expiresAt: Date? = nil,
        isWildcard: Bool = false
    ) {
        self.identifier = identifier
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.expiresAt = expiresAt
        self.isWildcard = isWildcard
    }
}

public struct ExtensionDescriptor: Sendable, Codable, Hashable {
    public let bundleIdentifier: String
    public let displayName: String
    public let isOptional: Bool
    public let isSelected: Bool
    public let lostFunctionalityIfRemoved: String

    public init(
        bundleIdentifier: String,
        displayName: String,
        isOptional: Bool = true,
        isSelected: Bool = true,
        lostFunctionalityIfRemoved: String
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.isOptional = isOptional
        self.isSelected = isSelected
        self.lostFunctionalityIfRemoved = lostFunctionalityIfRemoved
    }
}

public struct AppIDQuotaState: Sendable, Codable, Hashable {
    public let usedCount: Int
    public let maxCount: Int
    public let nextExpectedReleaseDate: Date?

    public init(usedCount: Int, maxCount: Int = 10, nextExpectedReleaseDate: Date? = nil) {
        self.usedCount = max(0, usedCount)
        self.maxCount = max(0, maxCount)
        self.nextExpectedReleaseDate = nextExpectedReleaseDate
    }

    public var availableCount: Int {
        max(0, maxCount - usedCount)
    }
}

public struct AppIDCostEstimate: Sendable, Codable, Hashable {
    public let totalNewIDsNeeded: Int
    public let mainAppRequiresNewID: Bool
    public let mainAppExistingMapping: String?
    public let extensionItems: [ExtensionCostItem]
    public let lostCapabilities: [String]
    public let fitsAvailableQuota: Bool
    public let availableQuota: Int
    public let nextReleaseDate: Date?

    public init(
        totalNewIDsNeeded: Int,
        mainAppRequiresNewID: Bool,
        mainAppExistingMapping: String?,
        extensionItems: [ExtensionCostItem],
        lostCapabilities: [String],
        fitsAvailableQuota: Bool,
        availableQuota: Int,
        nextReleaseDate: Date?
    ) {
        self.totalNewIDsNeeded = totalNewIDsNeeded
        self.mainAppRequiresNewID = mainAppRequiresNewID
        self.mainAppExistingMapping = mainAppExistingMapping
        self.extensionItems = extensionItems
        self.lostCapabilities = lostCapabilities
        self.fitsAvailableQuota = fitsAvailableQuota
        self.availableQuota = availableQuota
        self.nextReleaseDate = nextReleaseDate
    }
}

public struct CapacitySummarySnapshot: Sendable, Codable, Hashable {
    public let activeInstalledCount: Int
    public let hostCounted: Bool
    public let reservedCount: Int
    public let maxSlots: Int
    public let remainingKnownSlots: Int
    public let externalAppsState: ExternalAppsState
    public let appIDQuota: AppIDQuotaState
    public let activeReservations: [SlotReservation]
    public let lastCheckedAt: Date
    public let capacityStatusLine: String

    public init(
        activeInstalledCount: Int,
        hostCounted: Bool,
        reservedCount: Int,
        maxSlots: Int,
        remainingKnownSlots: Int,
        externalAppsState: ExternalAppsState,
        appIDQuota: AppIDQuotaState,
        activeReservations: [SlotReservation],
        lastCheckedAt: Date,
        capacityStatusLine: String
    ) {
        self.activeInstalledCount = activeInstalledCount
        self.hostCounted = hostCounted
        self.reservedCount = reservedCount
        self.maxSlots = maxSlots
        self.remainingKnownSlots = remainingKnownSlots
        self.externalAppsState = externalAppsState
        self.appIDQuota = appIDQuota
        self.activeReservations = activeReservations
        self.lastCheckedAt = lastCheckedAt
        self.capacityStatusLine = capacityStatusLine
    }
}
