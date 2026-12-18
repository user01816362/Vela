import Foundation
import VelaCore

public enum RefreshItemState: String, Sendable, Codable, Hashable, CaseIterable {
    case skippedRunning
    case skippedForeign
    case queued
    case sent
    case verified
    case unconfirmed
    case failed
}

public enum RunningActivityState: String, Sendable, Codable, Hashable, CaseIterable {
    case notRunning
    case confirmedRunning
    case unknown
}

public struct RefreshCandidate: Identifiable, Sendable, Codable, Hashable {
    public var id: UUID { appRecord.id }
    public let appRecord: AppRecord
    public let certificateExpiry: Date?
    public let profileExpiry: Date?
    public let isManagedByVela: Bool
    public let runningState: RunningActivityState
    public let hasVerifiedSelfRefreshRoute: Bool
    public let expectedProfileTargetBundleIDs: [String]

    public init(
        appRecord: AppRecord,
        certificateExpiry: Date? = nil,
        profileExpiry: Date? = nil,
        isManagedByVela: Bool = true,
        runningState: RunningActivityState = .notRunning,
        hasVerifiedSelfRefreshRoute: Bool = false,
        expectedProfileTargetBundleIDs: [String] = []
    ) {
        self.appRecord = appRecord
        self.certificateExpiry = certificateExpiry
        self.profileExpiry = profileExpiry
        self.isManagedByVela = isManagedByVela
        self.runningState = runningState
        self.hasVerifiedSelfRefreshRoute = hasVerifiedSelfRefreshRoute
        self.expectedProfileTargetBundleIDs = expectedProfileTargetBundleIDs
    }

    /// Earliest relevant expiry across certificate expiry and profile expiry (split explicitly).
    public var effectiveExpiryDate: Date? {
        switch (certificateExpiry, profileExpiry) {
        case (.some(let cert), .some(let prof)):
            return min(cert, prof)
        case (.some(let cert), .none):
            return cert
        case (.none, .some(let prof)):
            return prof
        case (.none, .none):
            return appRecord.effectiveExpiryDate
        }
    }
}

public struct RefreshPlanEntry: Identifiable, Sendable, Codable, Hashable {
    public var id: UUID { appID }
    public let appID: UUID
    public let bundleIdentifier: String
    public let displayName: String
    public let isHostApp: Bool
    public let effectiveExpiryDate: Date?
    public let certificateExpiry: Date?
    public let profileExpiry: Date?
    public let initialState: RefreshItemState
    public let skipReason: String?
    public let selfRefreshNotice: String?

    public init(
        appID: UUID,
        bundleIdentifier: String,
        displayName: String,
        isHostApp: Bool,
        effectiveExpiryDate: Date?,
        certificateExpiry: Date?,
        profileExpiry: Date?,
        initialState: RefreshItemState,
        skipReason: String? = nil,
        selfRefreshNotice: String? = nil
    ) {
        self.appID = appID
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.isHostApp = isHostApp
        self.effectiveExpiryDate = effectiveExpiryDate
        self.certificateExpiry = certificateExpiry
        self.profileExpiry = profileExpiry
        self.initialState = initialState
        self.skipReason = skipReason
        self.selfRefreshNotice = selfRefreshNotice
    }
}

public struct RefreshBatchPlan: Sendable, Codable, Hashable {
    public let eligibleApps: [RefreshPlanEntry]
    public let skippedApps: [RefreshPlanEntry]
    public let hostSelfRefreshEntry: RefreshPlanEntry?
    public let orderedExecutionQueue: [RefreshPlanEntry]

    public init(
        eligibleApps: [RefreshPlanEntry],
        skippedApps: [RefreshPlanEntry],
        hostSelfRefreshEntry: RefreshPlanEntry?,
        orderedExecutionQueue: [RefreshPlanEntry]
    ) {
        self.eligibleApps = eligibleApps
        self.skippedApps = skippedApps
        self.hostSelfRefreshEntry = hostSelfRefreshEntry
        self.orderedExecutionQueue = orderedExecutionQueue
    }
}

public struct RefreshItemResult: Identifiable, Sendable, Codable, Hashable {
    public var id: UUID { appID }
    public let appID: UUID
    public let bundleIdentifier: String
    public let displayName: String
    public let isHostApp: Bool
    public let state: RefreshItemState
    public let priorExpiryDate: Date?
    public let observedExpiryDate: Date?
    public let errorSummary: String?
    public let failedStage: String?
    public let attemptedAt: Date

    public init(
        appID: UUID,
        bundleIdentifier: String,
        displayName: String,
        isHostApp: Bool = false,
        state: RefreshItemState,
        priorExpiryDate: Date? = nil,
        observedExpiryDate: Date? = nil,
        errorSummary: String? = nil,
        failedStage: String? = nil,
        attemptedAt: Date = Date()
    ) {
        self.appID = appID
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.isHostApp = isHostApp
        self.state = state
        self.priorExpiryDate = priorExpiryDate
        self.observedExpiryDate = observedExpiryDate
        self.errorSummary = errorSummary
        self.failedStage = failedStage
        self.attemptedAt = attemptedAt
    }
}

public struct RefreshBatchResult: Sendable, Codable, Hashable {
    public let batchID: UUID
    public let results: [RefreshItemResult]
    public let lastAttemptedAt: Date
    public let lastVerifiedRenewalAt: Date?
    public let summaryLine: String
    public let persistedReceiptBeforeHostClose: Bool

    public init(
        batchID: UUID = UUID(),
        results: [RefreshItemResult],
        lastAttemptedAt: Date = Date(),
        lastVerifiedRenewalAt: Date? = nil,
        summaryLine: String,
        persistedReceiptBeforeHostClose: Bool = false
    ) {
        self.batchID = batchID
        self.results = results
        self.lastAttemptedAt = lastAttemptedAt
        self.lastVerifiedRenewalAt = lastVerifiedRenewalAt
        self.summaryLine = summaryLine
        self.persistedReceiptBeforeHostClose = persistedReceiptBeforeHostClose
    }
}

public struct ExpiryReminderGroup: Sendable, Codable, Hashable {
    public let triggerDate: Date
    public let earliestExpiryDate: Date
    public let affectedAppNames: [String]
    public let affectedAppIDs: [UUID]

    public init(
        triggerDate: Date,
        earliestExpiryDate: Date,
        affectedAppNames: [String],
        affectedAppIDs: [UUID]
    ) {
        self.triggerDate = triggerDate
        self.earliestExpiryDate = earliestExpiryDate
        self.affectedAppNames = affectedAppNames
        self.affectedAppIDs = affectedAppIDs
    }
}
