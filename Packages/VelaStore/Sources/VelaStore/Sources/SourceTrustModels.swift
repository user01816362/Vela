import Foundation

public enum DigestVerificationStatus: Sendable, Codable, Hashable {
    case matchesTrustedFeedDigest(calculatedSHA256: String, feedDigest: String)
    case hashCalculatedNoFeedDigest(calculatedSHA256: String)
    case mismatch(calculatedSHA256: String, expectedFeedDigest: String)

    /// Distinguishes agreement with a feed digest from a standalone calculated hash (P5).
    public var statusLabel: String {
        switch self {
        case .matchesTrustedFeedDigest:
            return "Matches trusted feed digest"
        case .hashCalculatedNoFeedDigest:
            return "Hash calculated"
        case .mismatch:
            return "Digest mismatch"
        }
    }

    public var allowsInstallation: Bool {
        switch self {
        case .matchesTrustedFeedDigest, .hashCalculatedNoFeedDigest:
            return true
        case .mismatch:
            return false
        }
    }
}

public struct PermissionDelta: Sendable, Codable, Hashable {
    public enum ChangeKind: String, Sendable, Codable, Hashable, CaseIterable {
        case added
        case removed
        case descriptionChanged
    }

    public let permissionName: String
    public let changeKind: ChangeKind
    public let previousDescription: String?
    public let newDescription: String?

    public init(
        permissionName: String,
        changeKind: ChangeKind,
        previousDescription: String? = nil,
        newDescription: String? = nil
    ) {
        self.permissionName = permissionName
        self.changeKind = changeKind
        self.previousDescription = previousDescription
        self.newDescription = newDescription
    }
}

public struct DomainChangeComparison: Sendable, Codable, Hashable {
    public let bundleIdentifier: String
    public let oldDomain: String
    public let newDomain: String
    public let oldPublisherName: String
    public let newPublisherName: String
    public let version: String
    public let permissionDeltas: [PermissionDelta]
    public let digestStatus: DigestVerificationStatus
    public let requiresExplicitUserReview: Bool
    public let reason: String

    public init(
        bundleIdentifier: String,
        oldDomain: String,
        newDomain: String,
        oldPublisherName: String,
        newPublisherName: String,
        version: String,
        permissionDeltas: [PermissionDelta],
        digestStatus: DigestVerificationStatus,
        requiresExplicitUserReview: Bool = true,
        reason: String
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.oldDomain = oldDomain.lowercased()
        self.newDomain = newDomain.lowercased()
        self.oldPublisherName = oldPublisherName
        self.newPublisherName = newPublisherName
        self.version = version
        self.permissionDeltas = permissionDeltas
        self.digestStatus = digestStatus
        self.requiresExplicitUserReview = requiresExplicitUserReview
        self.reason = reason
    }
}

public struct ReleaseCompatibilitySplit: Sendable, Codable, Hashable {
    public let latestCompatible: SourceVersionEntry?
    public let compatibleReleases: [SourceVersionEntry]
    public let incompatibleOSReleases: [SourceVersionEntry]
    public let nonIOSReleases: [SourceVersionEntry]

    public init(
        latestCompatible: SourceVersionEntry?,
        compatibleReleases: [SourceVersionEntry],
        incompatibleOSReleases: [SourceVersionEntry],
        nonIOSReleases: [SourceVersionEntry]
    ) {
        self.latestCompatible = latestCompatible
        self.compatibleReleases = compatibleReleases
        self.incompatibleOSReleases = incompatibleOSReleases
        self.nonIOSReleases = nonIOSReleases
    }
}

public enum SourceCandidatePromotionDecision: Sendable, Codable, Hashable {
    case approvedSameOrigin
    case requiresOriginComparison(DomainChangeComparison)
    case blockedDigestMismatch(calculated: String, expected: String)
    case blockedInsecureRedirect(reason: String)
}
