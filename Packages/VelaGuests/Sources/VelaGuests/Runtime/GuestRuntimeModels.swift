import Foundation

public enum GuestTrustPolicy: String, Sendable, Codable, Hashable, CaseIterable {
    /// Default policy until host/guest process isolation is proven on physical hardware (`START-HERE.md`).
    case trustedOwnedFixtureOnly
    case verifiedIsolated
}

public enum GuestJITRequirement: String, Sendable, Codable, Hashable, CaseIterable {
    case notRequired
    case optional
    case required
    case unknown
}

public struct GuestFixtureDescriptor: Sendable, Codable, Hashable {
    public let appID: UUID
    public let bundleIdentifier: String
    public let appName: String
    public let versionDisplay: String
    public let isTrustedOwnedFixture: Bool
    public let isHidden: Bool
    public let jitRequirement: GuestJITRequirement

    public init(
        appID: UUID,
        bundleIdentifier: String,
        appName: String,
        versionDisplay: String,
        isTrustedOwnedFixture: Bool,
        isHidden: Bool = false,
        jitRequirement: GuestJITRequirement = .unknown
    ) {
        self.appID = appID
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.versionDisplay = versionDisplay
        self.isTrustedOwnedFixture = isTrustedOwnedFixture
        self.isHidden = isHidden
        self.jitRequirement = jitRequirement
    }
}

/// Keeps host entitlements, extension entitlements, signing test library validation,
/// and guest process isolation strictly separate (`JITLess.md`).
public struct HostRuntimeReadiness: Sendable, Codable, Hashable {
    public let hostEntitlementsValid: Bool
    public let extensionEntitlementsValid: Bool
    /// Passing a signing test library check NEVER proves a specific guest launches.
    public let signingTestLibraryPassed: Bool
    public let guestProcessIsolationProven: Bool
    public let blockingReason: String?

    public init(
        hostEntitlementsValid: Bool,
        extensionEntitlementsValid: Bool,
        signingTestLibraryPassed: Bool,
        guestProcessIsolationProven: Bool = false,
        blockingReason: String? = nil
    ) {
        self.hostEntitlementsValid = hostEntitlementsValid
        self.extensionEntitlementsValid = extensionEntitlementsValid
        self.signingTestLibraryPassed = signingTestLibraryPassed
        self.guestProcessIsolationProven = guestProcessIsolationProven
        self.blockingReason = blockingReason
    }
}

public struct ContainerLease: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public let appID: UUID
    public let containerID: UUID
    public let containerName: String
    public let sceneIdentifier: String
    public let acquiredAt: Date
    public var deliveredURLs: [URL]

    public init(
        id: UUID = UUID(),
        appID: UUID,
        containerID: UUID,
        containerName: String,
        sceneIdentifier: String,
        acquiredAt: Date = Date(),
        deliveredURLs: [URL] = []
    ) {
        self.id = id
        self.appID = appID
        self.containerID = containerID
        self.containerName = containerName
        self.sceneIdentifier = sceneIdentifier
        self.acquiredAt = acquiredAt
        self.deliveredURLs = deliveredURLs
    }
}

public enum GuestRecoveryOption: String, Sendable, Codable, Hashable, CaseIterable {
    case startWithNewData
    case restorePreviousVersion
    case viewDiagnostics
}

public struct GuestCrashState: Sendable, Codable, Hashable {
    public let appID: UUID
    public let containerID: UUID
    public let lastSuccessfulLaunchAt: Date?
    public let lastSuccessfulVersion: String?
    public let consecutiveFailureCount: Int
    public let lastFailedStage: String?
    public let lastFailedVersion: String?
    public let isCrashLoopGuarded: Bool
    public let recoveryOptions: [GuestRecoveryOption]
    /// Automatic relaunch loops are permanently prohibited.
    public let autoRelaunchPermitted: Bool

    public init(
        appID: UUID,
        containerID: UUID,
        lastSuccessfulLaunchAt: Date? = nil,
        lastSuccessfulVersion: String? = nil,
        consecutiveFailureCount: Int = 0,
        lastFailedStage: String? = nil,
        lastFailedVersion: String? = nil,
        isCrashLoopGuarded: Bool = false,
        recoveryOptions: [GuestRecoveryOption] = [.startWithNewData, .restorePreviousVersion, .viewDiagnostics],
        autoRelaunchPermitted: Bool = false
    ) {
        self.appID = appID
        self.containerID = containerID
        self.lastSuccessfulLaunchAt = lastSuccessfulLaunchAt
        self.lastSuccessfulVersion = lastSuccessfulVersion
        self.consecutiveFailureCount = max(0, consecutiveFailureCount)
        self.lastFailedStage = lastFailedStage
        self.lastFailedVersion = lastFailedVersion
        self.isCrashLoopGuarded = isCrashLoopGuarded
        self.recoveryOptions = recoveryOptions
        self.autoRelaunchPermitted = false
    }
}

public enum GuestLaunchOutcome: Sendable, Codable, Hashable {
    case launched(lease: ContainerLease, signingTestLibraryVerifiedSeparately: Bool)
    case reusedExistingWindow(lease: ContainerLease, deliveredPendingURL: URL?)
    case deduplicatedInFlight(containerID: UUID, queuedURL: URL?)
    case blockedByEntitlements(reason: String, signingTestPassedSeparately: Bool)
    case blockedByTrustBoundary(policy: GuestTrustPolicy, reason: String)
    case blockedByMissingData(containerName: String, canReconnect: Bool, canChooseAnother: Bool)
    case blockedByBusySession(activeContainerName: String, activeSceneIdentifier: String, canCancel: Bool)
    case blockedByCrashLoop(state: GuestCrashState)
    case crashedAtStage(stage: String, containerName: String, version: String, crashState: GuestCrashState)
}
