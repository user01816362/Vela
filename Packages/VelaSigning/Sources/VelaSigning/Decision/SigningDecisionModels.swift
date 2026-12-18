import Foundation
import VelaCore

public enum ReadinessState: String, Sendable, Codable, Hashable, CaseIterable {
    case ready
    case actionRequired
    case blocked
    case unknown
}

public enum JITRequirementStatus: String, Sendable, Codable, Hashable, CaseIterable {
    case notRequired
    case optional
    case required
    case unknown
}

public struct EvidenceItem: Sendable, Codable, Hashable {
    public let layer: CapabilityLayer
    public let targetName: String
    public let key: String
    public let status: FeatureEvidenceStatus
    public let confidence: VerificationConfidence
    public let detail: String

    public init(
        layer: CapabilityLayer,
        targetName: String,
        key: String,
        status: FeatureEvidenceStatus,
        confidence: VerificationConfidence,
        detail: String
    ) {
        self.layer = layer
        self.targetName = targetName
        self.key = key
        self.status = status
        self.confidence = confidence
        self.detail = detail
    }
}

public struct SigningBlocker: Sendable, Codable, Hashable {
    public let targetName: String
    public let failedCheck: String
    public let plainLanguageReason: String
    public let correctiveAction: String
    public let routeTarget: VelaRouteTarget?
    public let isHardBlocker: Bool

    public init(
        targetName: String,
        failedCheck: String,
        plainLanguageReason: String,
        correctiveAction: String,
        routeTarget: VelaRouteTarget? = nil,
        isHardBlocker: Bool = true
    ) {
        self.targetName = targetName
        self.failedCheck = failedCheck
        self.plainLanguageReason = plainLanguageReason
        self.correctiveAction = correctiveAction
        self.routeTarget = routeTarget
        self.isHardBlocker = isHardBlocker
    }
}

public struct ExtensionCostItem: Sendable, Codable, Hashable {
    public let bundleIdentifier: String
    public let displayName: String
    public let isOptional: Bool
    public let isIncluded: Bool
    public let requiresNewAppID: Bool
    public let existingMapping: String?
    public let lostCapabilityIfRemoved: String

    public init(
        bundleIdentifier: String,
        displayName: String,
        isOptional: Bool,
        isIncluded: Bool,
        requiresNewAppID: Bool,
        existingMapping: String? = nil,
        lostCapabilityIfRemoved: String
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.isOptional = isOptional
        self.isIncluded = isIncluded
        self.requiresNewAppID = requiresNewAppID
        self.existingMapping = existingMapping
        self.lostCapabilityIfRemoved = lostCapabilityIfRemoved
    }
}

public struct TargetEntitlementAudit: Sendable, Codable, Hashable {
    public let targetName: String
    public let getTaskAllow: Bool?
    public let appGroups: [String]
    public let sharedAppGroupsIntersection: [String]
    public let keychainGroups: [String]
    public let hasHostOnlyKeychainGroup: Bool
    public let extensionPresent: Bool
    public let appIDPrefixMatchesTeamID: Bool?
    public let provisioningKind: ProvisioningProfileKind
    public let appGroupPathAccessible: Bool?
    public let appIDPrefix: String?
    public let teamID: String?
    public let bundleIdentifier: String?
    public let certificateExpiry: Date?
    public let profileExpiry: Date?

    public init(
        targetName: String,
        getTaskAllow: Bool?,
        appGroups: [String],
        sharedAppGroupsIntersection: [String],
        keychainGroups: [String],
        hasHostOnlyKeychainGroup: Bool,
        extensionPresent: Bool,
        appIDPrefixMatchesTeamID: Bool?,
        provisioningKind: ProvisioningProfileKind,
        appGroupPathAccessible: Bool? = nil,
        appIDPrefix: String? = nil,
        teamID: String? = nil,
        bundleIdentifier: String? = nil,
        certificateExpiry: Date? = nil,
        profileExpiry: Date? = nil
    ) {
        self.targetName = targetName
        self.getTaskAllow = getTaskAllow
        self.appGroups = appGroups
        self.sharedAppGroupsIntersection = sharedAppGroupsIntersection
        self.keychainGroups = keychainGroups
        self.hasHostOnlyKeychainGroup = hasHostOnlyKeychainGroup
        self.extensionPresent = extensionPresent
        self.appIDPrefixMatchesTeamID = appIDPrefixMatchesTeamID
        self.provisioningKind = provisioningKind
        self.appGroupPathAccessible = appGroupPathAccessible
        self.appIDPrefix = appIDPrefix
        self.teamID = teamID
        self.bundleIdentifier = bundleIdentifier
        self.certificateExpiry = certificateExpiry
        self.profileExpiry = profileExpiry
    }
}

public struct SigningReadinessReport: Sendable, Codable, Hashable {
    public let outcome: IntendedOutcome
    public let readiness: ReadinessState
    public let confidence: VerificationConfidence
    public let evidence: [EvidenceItem]
    public let blockers: [SigningBlocker]
    public let slotCost: Int
    public let appIDCost: Int
    public let extensionCosts: [ExtensionCostItem]
    public let hostAudit: TargetEntitlementAudit?
    public let extensionAudit: TargetEntitlementAudit?
    public let certificateExpiry: Date?
    public let profileExpiry: Date?
    public let lastCheckedAt: Date

    public init(
        outcome: IntendedOutcome,
        readiness: ReadinessState,
        confidence: VerificationConfidence,
        evidence: [EvidenceItem],
        blockers: [SigningBlocker],
        slotCost: Int,
        appIDCost: Int,
        extensionCosts: [ExtensionCostItem],
        hostAudit: TargetEntitlementAudit? = nil,
        extensionAudit: TargetEntitlementAudit? = nil,
        certificateExpiry: Date? = nil,
        profileExpiry: Date? = nil,
        lastCheckedAt: Date
    ) {
        self.outcome = outcome
        self.readiness = readiness
        self.confidence = confidence
        self.evidence = evidence
        self.blockers = blockers
        self.slotCost = slotCost
        self.appIDCost = appIDCost
        self.extensionCosts = extensionCosts
        self.hostAudit = hostAudit
        self.extensionAudit = extensionAudit
        self.certificateExpiry = certificateExpiry
        self.profileExpiry = profileExpiry
        self.lastCheckedAt = lastCheckedAt
    }
}

public struct TargetLayerSnapshot: Sendable, Codable, Hashable {
    public let targetName: String
    public let isInstalled: Bool
    public let expectedBundleID: String?
    public let requestedEntitlements: EntitlementSet?
    public let authorizedProfile: ProvisioningProfileInfo?
    public let signedExecutable: SignedExecutableEvidence?
    public let observedAppGroupAccessible: Bool?
    public let hostOnlyKeychainGroupIdentifier: String?
    public let requiredSharedKeychainGroups: [String]

    public init(
        targetName: String,
        isInstalled: Bool = true,
        expectedBundleID: String? = nil,
        requestedEntitlements: EntitlementSet? = nil,
        authorizedProfile: ProvisioningProfileInfo? = nil,
        signedExecutable: SignedExecutableEvidence? = nil,
        observedAppGroupAccessible: Bool? = nil,
        hostOnlyKeychainGroupIdentifier: String? = nil,
        requiredSharedKeychainGroups: [String] = []
    ) {
        self.targetName = targetName
        self.isInstalled = isInstalled
        self.expectedBundleID = expectedBundleID
        self.requestedEntitlements = requestedEntitlements
        self.authorizedProfile = authorizedProfile
        self.signedExecutable = signedExecutable
        self.observedAppGroupAccessible = observedAppGroupAccessible
        self.hostOnlyKeychainGroupIdentifier = hostOnlyKeychainGroupIdentifier
        self.requiredSharedKeychainGroups = requiredSharedKeychainGroups
    }
}

public struct SigningAssessmentContext: Sendable, Codable, Hashable {
    public let appName: String
    public let targetBundleID: String
    public let isFairPlayEncrypted: Bool
    public let hostSnapshot: TargetLayerSnapshot?
    public let extensionSnapshot: TargetLayerSnapshot?
    public let targetProfile: ProvisioningProfileInfo?
    public let targetRequestedEntitlements: EntitlementSet?
    public let importedIdentity: SigningIdentityRecord?
    public let knownHostTeamID: String?
    public let deviceUDID: String?
    public let slotCost: Int
    public let remainingKnownSlots: Int?
    public let availableAppIDs: Int?
    public let extensionCosts: [ExtensionCostItem]
    public let appIDCost: Int
    public let testLibraryPassed: Bool?
    public let guestLaunchVerified: Bool?
    public let jitRequirement: JITRequirementStatus
    public let enforceLiveContainer128GroupModel: Bool
    public let referenceDate: Date

    public init(
        appName: String,
        targetBundleID: String,
        isFairPlayEncrypted: Bool = false,
        hostSnapshot: TargetLayerSnapshot? = nil,
        extensionSnapshot: TargetLayerSnapshot? = nil,
        targetProfile: ProvisioningProfileInfo? = nil,
        targetRequestedEntitlements: EntitlementSet? = nil,
        importedIdentity: SigningIdentityRecord? = nil,
        knownHostTeamID: String? = nil,
        deviceUDID: String? = nil,
        slotCost: Int = 1,
        remainingKnownSlots: Int? = nil,
        availableAppIDs: Int? = nil,
        extensionCosts: [ExtensionCostItem] = [],
        appIDCost: Int = 0,
        testLibraryPassed: Bool? = nil,
        guestLaunchVerified: Bool? = nil,
        jitRequirement: JITRequirementStatus = .unknown,
        enforceLiveContainer128GroupModel: Bool = false,
        referenceDate: Date = Date()
    ) {
        self.appName = appName
        self.targetBundleID = targetBundleID
        self.isFairPlayEncrypted = isFairPlayEncrypted
        self.hostSnapshot = hostSnapshot
        self.extensionSnapshot = extensionSnapshot
        self.targetProfile = targetProfile
        self.targetRequestedEntitlements = targetRequestedEntitlements
        self.importedIdentity = importedIdentity
        self.knownHostTeamID = knownHostTeamID
        self.deviceUDID = deviceUDID
        self.slotCost = slotCost
        self.remainingKnownSlots = remainingKnownSlots
        self.availableAppIDs = availableAppIDs
        self.extensionCosts = extensionCosts
        self.appIDCost = appIDCost
        self.testLibraryPassed = testLibraryPassed
        self.guestLaunchVerified = guestLaunchVerified
        self.jitRequirement = jitRequirement
        self.enforceLiveContainer128GroupModel = enforceLiveContainer128GroupModel
        self.referenceDate = referenceDate
    }
}
