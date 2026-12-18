import Foundation
import VelaCore
import VelaSigning

/// Convenience alias matching `VelaSigning.CapacitySummarySnapshot`.
public typealias CapacitySnapshot = CapacitySummarySnapshot

public enum GuestLaunchStatus: String, Sendable, Codable, Hashable, CaseIterable {
    case notAttempted
    case launchVerified
    case crashedOnLaunch
    case crashLoopDetected
    case blockedByIsolation
    case staleContainerLink
    case unknown
}

/// Lightweight, acyclic snapshot of guest runtime state passed from `VelaApp` into `VelaAssistant`.
public struct GuestHelpSnapshot: Sendable, Codable, Hashable {
    public let appID: UUID?
    public let appName: String
    public let bundleIdentifier: String
    public let testLibraryPassed: Bool?
    public let launchStatus: GuestLaunchStatus
    public let activeContainerName: String?
    public let hasStaleContainerLink: Bool
    public let credentialGroupIsolated: Bool?
    public let consecutiveCrashCount: Int
    public let lastLaunchAttemptAt: Date?

    public init(
        appID: UUID? = nil,
        appName: String,
        bundleIdentifier: String,
        testLibraryPassed: Bool? = nil,
        launchStatus: GuestLaunchStatus = .notAttempted,
        activeContainerName: String? = nil,
        hasStaleContainerLink: Bool = false,
        credentialGroupIsolated: Bool? = nil,
        consecutiveCrashCount: Int = 0,
        lastLaunchAttemptAt: Date? = nil
    ) {
        self.appID = appID
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.testLibraryPassed = testLibraryPassed
        self.launchStatus = launchStatus
        self.activeContainerName = activeContainerName
        self.hasStaleContainerLink = hasStaleContainerLink
        self.credentialGroupIsolated = credentialGroupIsolated
        self.consecutiveCrashCount = max(0, consecutiveCrashCount)
        self.lastLaunchAttemptAt = lastLaunchAttemptAt
    }
}

public enum StoreRetrievalState: String, Sendable, Codable, Hashable, CaseIterable {
    case available
    case appStoreHandoffOnly
    case testFlightHandoffOnly
    case sourceStale
    case digestMismatch
    case accountMismatch
    case pausedOrSkippedVersion
    case unknown
}

/// Lightweight, acyclic snapshot of Store/source state passed from `VelaApp` into `VelaAssistant`.
public struct StoreHelpSnapshot: Sendable, Codable, Hashable {
    public let sourceID: String?
    public let sourceDomain: String?
    public let bundleIdentifier: String
    public let appName: String
    public let storefrontRegion: String?
    public let purchasingAccountID: String?
    public let retrievalState: StoreRetrievalState
    public let skippedOrPausedVersion: String?
    public let lastRefreshedAt: Date?

    public init(
        sourceID: String? = nil,
        sourceDomain: String? = nil,
        bundleIdentifier: String,
        appName: String,
        storefrontRegion: String? = nil,
        purchasingAccountID: String? = nil,
        retrievalState: StoreRetrievalState = .unknown,
        skippedOrPausedVersion: String? = nil,
        lastRefreshedAt: Date? = nil
    ) {
        self.sourceID = sourceID
        self.sourceDomain = sourceDomain
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.storefrontRegion = storefrontRegion
        self.purchasingAccountID = purchasingAccountID
        self.retrievalState = retrievalState
        self.skippedOrPausedVersion = skippedOrPausedVersion
        self.lastRefreshedAt = lastRefreshedAt
    }
}

public struct HelpDiagnosticInput: Sendable, Codable, Hashable {
    public let question: String?
    public let app: AppRecord?
    public let job: JobRecord?
    public let readinessReport: SigningReadinessReport?
    public let capacity: CapacitySummarySnapshot?
    public let guest: GuestHelpSnapshot?
    public let store: StoreHelpSnapshot?
    public let activeAccountID: String?
    public let activeTeamID: String?
    public let developerMode: DeveloperModeStatus
    public let redactionPolicy: RedactionPolicy
    public let referenceDate: Date

    public init(
        question: String? = nil,
        app: AppRecord? = nil,
        job: JobRecord? = nil,
        readinessReport: SigningReadinessReport? = nil,
        capacity: CapacitySummarySnapshot? = nil,
        guest: GuestHelpSnapshot? = nil,
        store: StoreHelpSnapshot? = nil,
        activeAccountID: String? = nil,
        activeTeamID: String? = nil,
        developerMode: DeveloperModeStatus = .unknown,
        redactionPolicy: RedactionPolicy = RedactionPolicy(),
        referenceDate: Date = Date()
    ) {
        self.question = question
        self.app = app
        self.job = job
        self.readinessReport = readinessReport
        self.capacity = capacity
        self.guest = guest
        self.store = store
        self.activeAccountID = activeAccountID
        self.activeTeamID = activeTeamID
        self.developerMode = developerMode
        self.redactionPolicy = redactionPolicy
        self.referenceDate = referenceDate
    }
}

/// Typed navigation action returned by deterministic diagnostics.
/// Strictly routes to real Vela UI screens and NEVER mutates app state directly from text.
public struct HelpNavigationAction: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let title: String
    public let target: VelaRouteTarget
    public let isDestructive: Bool

    public init(
        id: String,
        title: String,
        target: VelaRouteTarget,
        isDestructive: Bool = false
    ) {
        self.id = id
        self.title = title
        self.target = target
        self.isDestructive = isDestructive
    }
}

public enum HelpDiagnosticCategory: String, Sendable, Codable, Hashable, CaseIterable {
    case slotReserved
    case slotsFull
    case appIDQuotaExhausted
    case guestLaunchCrash
    case guestIsolation
    case credentialMissing
    case credentialExpiredOrRevoked
    case trustOffline
    case entitlementMismatch
    case restoreIncomplete
    case fairPlayEncrypted
    case storeRetrieval
    case developerModeDisabled
    case ready
    case general
}

public struct DeterministicHelpAnswer: Sendable, Codable, Hashable {
    public let headline: String
    public let explanation: String
    public let evidenceBullets: [String]
    public let proposedActions: [HelpNavigationAction]
    public let contextFingerprint: String
    public let category: HelpDiagnosticCategory
    public let confidence: VerificationConfidence
    public let generatedAt: Date

    public init(
        headline: String,
        explanation: String,
        evidenceBullets: [String],
        proposedActions: [HelpNavigationAction],
        contextFingerprint: String,
        category: HelpDiagnosticCategory,
        confidence: VerificationConfidence,
        generatedAt: Date
    ) {
        self.headline = headline
        self.explanation = explanation
        self.evidenceBullets = evidenceBullets
        self.proposedActions = proposedActions
        self.contextFingerprint = contextFingerprint
        self.category = category
        self.confidence = confidence
        self.generatedAt = generatedAt
    }

    public func isOutdated(comparedTo currentFingerprint: String) -> Bool {
        contextFingerprint != currentFingerprint
    }

    public func stalenessNotice(comparedTo currentFingerprint: String) -> String? {
        guard isOutdated(comparedTo: currentFingerprint) else { return nil }
        return "App state, queue reservations, or account context changed. Refresh this guidance before acting."
    }
}
