import CryptoKit
import Foundation
import VelaCore

/// Explicit IPA customization options (NO dylib injection, NO binary patching, NO DRM removal).
public struct IPACustomizationOptions: Sendable, Codable, Hashable {
    public var customDisplayName: String?
    public var customBundleIdentifier: String?
    public var customIconDigest: String?
    public var removedExtensionBundleIDs: Set<String>

    public init(
        customDisplayName: String? = nil,
        customBundleIdentifier: String? = nil,
        customIconDigest: String? = nil,
        removedExtensionBundleIDs: Set<String> = []
    ) {
        self.customDisplayName = customDisplayName
        self.customBundleIdentifier = customBundleIdentifier
        self.customIconDigest = customIconDigest
        self.removedExtensionBundleIDs = removedExtensionBundleIDs
    }

    public var hasModifications: Bool {
        customDisplayName != nil
            || customBundleIdentifier != nil
            || customIconDigest != nil
            || !removedExtensionBundleIDs.isEmpty
    }

    public func consequenceWarnings(
        originalBundleID: String,
        availableExtensions: [ExtensionDescriptor]
    ) -> [String] {
        var warnings: [String] = []
        if let customBundleID = customBundleIdentifier, customBundleID != originalBundleID {
            warnings.append("Changing the bundle identifier to '\(customBundleID)' treats this as a separate app; existing app data under '\(originalBundleID)' will not carry over automatically.")
        }
        for ext in availableExtensions where removedExtensionBundleIDs.contains(ext.bundleIdentifier) {
            warnings.append("Removing \(ext.displayName) disables: \(ext.lostFunctionalityIfRemoved)")
        }
        return warnings
    }
}

/// Deterministic artifact reuse cache key covering every input that affects signed bytes.
/// A matching app name or version alone is never sufficient for reuse (`JITLess.md`).
public struct SigningArtifactCacheKey: Sendable, Codable, Hashable {
    public let inputIPADigest: String
    public let nestedCodeDigests: [String: String]
    public let customizationOptions: IPACustomizationOptions
    public let bundleIDMappings: [String: String]
    public let signerFingerprint: String
    public let profileDigestsByTarget: [String: String]
    public let pipelineVersion: String

    public init(
        inputIPADigest: String,
        nestedCodeDigests: [String: String],
        customizationOptions: IPACustomizationOptions,
        bundleIDMappings: [String: String],
        signerFingerprint: String,
        profileDigestsByTarget: [String: String],
        pipelineVersion: String
    ) {
        self.inputIPADigest = inputIPADigest
        self.nestedCodeDigests = nestedCodeDigests
        self.customizationOptions = customizationOptions
        self.bundleIDMappings = bundleIDMappings
        self.signerFingerprint = signerFingerprint
        self.profileDigestsByTarget = profileDigestsByTarget
        self.pipelineVersion = pipelineVersion
    }

    public var deterministicHash: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = (try? encoder.encode(self)) ?? Data()
        return SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    }
}

public struct CachedSignedArtifact: Sendable, Codable, Hashable {
    public let cacheKey: SigningArtifactCacheKey
    public let outputRelativePath: String
    public let outputDigestSHA256: String
    public let signedAt: Date
    public let signerTeamID: String?
    public let osBuildAtSigning: String
    public let targetExpiries: [String: Date]

    public init(
        cacheKey: SigningArtifactCacheKey,
        outputRelativePath: String,
        outputDigestSHA256: String,
        signedAt: Date,
        signerTeamID: String?,
        osBuildAtSigning: String,
        targetExpiries: [String: Date]
    ) {
        self.cacheKey = cacheKey
        self.outputRelativePath = outputRelativePath
        self.outputDigestSHA256 = outputDigestSHA256
        self.signedAt = signedAt
        self.signerTeamID = signerTeamID
        self.osBuildAtSigning = osBuildAtSigning
        self.targetExpiries = targetExpiries
    }
}

/// Captures the user-approved signing plan at Review time so authorization drift
/// after a long wait is caught before commit (P6).
public struct SigningPlanSnapshot: Sendable, Codable, Hashable {
    public let artifactDigest: String
    public let targetBundleIDs: [String]
    public let signerFingerprint: String
    public let teamID: String?
    public let profileDigestsByTarget: [String: String]
    public let reviewedAt: Date

    public init(
        artifactDigest: String,
        targetBundleIDs: [String],
        signerFingerprint: String,
        teamID: String?,
        profileDigestsByTarget: [String: String],
        reviewedAt: Date = Date()
    ) {
        self.artifactDigest = artifactDigest
        self.targetBundleIDs = targetBundleIDs
        self.signerFingerprint = signerFingerprint
        self.teamID = teamID
        self.profileDigestsByTarget = profileDigestsByTarget
        self.reviewedAt = reviewedAt
    }
}

public struct SigningTargetDescriptor: Sendable, Codable, Hashable {
    public let relativePath: String
    public let originalBundleID: String
    public let mappedBundleID: String
    public let depth: Int
    public let isMainApp: Bool
    public let contentDigestSHA256: String

    public init(
        relativePath: String,
        originalBundleID: String,
        mappedBundleID: String,
        depth: Int,
        isMainApp: Bool,
        contentDigestSHA256: String
    ) {
        self.relativePath = relativePath
        self.originalBundleID = originalBundleID
        self.mappedBundleID = mappedBundleID
        self.depth = depth
        self.isMainApp = isMainApp
        self.contentDigestSHA256 = contentDigestSHA256
    }
}

public struct SignedPackageResult: Sendable, Codable, Hashable {
    public let outputURL: URL
    public let outputDigestSHA256: String
    public let reusedCachedArtifact: Bool
    public let originalUntouchedDigest: String
    public let signedTargetsInOrder: [String]
    public let preservedBundleMappings: [String: String]
    public let wasModifiedOnly: Bool
    public let customizationWarnings: [String]
    public let completedAt: Date

    public init(
        outputURL: URL,
        outputDigestSHA256: String,
        reusedCachedArtifact: Bool,
        originalUntouchedDigest: String,
        signedTargetsInOrder: [String],
        preservedBundleMappings: [String: String],
        wasModifiedOnly: Bool = false,
        customizationWarnings: [String],
        completedAt: Date
    ) {
        self.outputURL = outputURL
        self.outputDigestSHA256 = outputDigestSHA256
        self.reusedCachedArtifact = reusedCachedArtifact
        self.originalUntouchedDigest = originalUntouchedDigest
        self.signedTargetsInOrder = signedTargetsInOrder
        self.preservedBundleMappings = preservedBundleMappings
        self.wasModifiedOnly = wasModifiedOnly
        self.customizationWarnings = customizationWarnings
        self.completedAt = completedAt
    }
}

public protocol TargetCodeSignerProtocol: Sendable {
    func signTarget(
        target: SigningTargetDescriptor,
        stagedIPAURL: URL,
        profile: ProvisioningProfileInfo,
        identity: SigningIdentityRecord
    ) async throws -> String
}

public struct SigningPipelineRequest: Sendable, Codable, Hashable {
    public let sourceIPAURL: URL
    public let appName: String
    public let mainBundleID: String
    public let nestedTargets: [SigningTargetDescriptor]
    public let availableExtensions: [ExtensionDescriptor]
    public let customizationOptions: IPACustomizationOptions
    public let identity: SigningIdentityRecord
    public let profilesByTarget: [String: ProvisioningProfileInfo]
    public let approvedPlan: SigningPlanSnapshot?
    public let currentOSBuild: String
    public let now: Date

    public init(
        sourceIPAURL: URL,
        appName: String,
        mainBundleID: String,
        nestedTargets: [SigningTargetDescriptor],
        availableExtensions: [ExtensionDescriptor] = [],
        customizationOptions: IPACustomizationOptions = IPACustomizationOptions(),
        identity: SigningIdentityRecord,
        profilesByTarget: [String: ProvisioningProfileInfo],
        approvedPlan: SigningPlanSnapshot? = nil,
        currentOSBuild: String = "27A000",
        now: Date = Date()
    ) {
        self.sourceIPAURL = sourceIPAURL
        self.appName = appName
        self.mainBundleID = mainBundleID
        self.nestedTargets = nestedTargets
        self.availableExtensions = availableExtensions
        self.customizationOptions = customizationOptions
        self.identity = identity
        self.profilesByTarget = profilesByTarget
        self.approvedPlan = approvedPlan
        self.currentOSBuild = currentOSBuild
        self.now = now
    }
}

/// Request wrapper for single-unpack real archive signing via `PureSwiftCodeSigner`,
/// combining a `SigningPipelineRequest` (including P6 plan & cache metadata) with the
/// in-memory `LoadedSigningCredential` and verbatim `.mobileprovision` payloads.
public struct ArchiveSigningRequest: Sendable {
    public let pipelineRequest: SigningPipelineRequest
    public let credential: LoadedSigningCredential?
    public let rawProfilesByBundleID: [String: Data]
    public let customIconPNGData: Data?

    public init(
        pipelineRequest: SigningPipelineRequest,
        credential: LoadedSigningCredential?,
        rawProfilesByBundleID: [String: Data],
        customIconPNGData: Data? = nil
    ) {
        self.pipelineRequest = pipelineRequest
        self.credential = credential
        self.rawProfilesByBundleID = rawProfilesByBundleID
        self.customIconPNGData = customIconPNGData
    }
}
