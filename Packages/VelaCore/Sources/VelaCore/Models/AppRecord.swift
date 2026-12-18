import Foundation

public enum AppCopyKind: String, Sendable, Codable, Hashable, CaseIterable {
    case savedFile
    case signedOutput
    case installedOnDevice
    case inactiveBackup
    case guestInVela
}

public enum IntendedOutcome: String, Sendable, Codable, Hashable, CaseIterable {
    case installOnDevice
    case runInVela
    case signAndExport
}

public enum VerificationConfidence: String, Sendable, Codable, Hashable, CaseIterable {
    case verified
    case estimated
    case unknown
    case unavailable
}

public enum FeatureEvidenceStatus: String, Sendable, Codable, Hashable, CaseIterable {
    case pending
    case verified
    case blocked
    case failed
    case deferred
}

public struct AppVersionDescriptor: Sendable, Codable, Hashable {
    public var marketingVersion: String
    public var buildNumber: String?
    public var minimumOSVersion: String?
    public var sizeBytes: Int64?
    public var sha256Digest: String?
    public var releaseChannel: String
    public var releaseDate: Date?
    public var releaseNotes: String?
    public var isBeta: Bool

    public init(
        marketingVersion: String,
        buildNumber: String? = nil,
        minimumOSVersion: String? = nil,
        sizeBytes: Int64? = nil,
        sha256Digest: String? = nil,
        releaseChannel: String = "stable",
        releaseDate: Date? = nil,
        releaseNotes: String? = nil,
        isBeta: Bool = false
    ) {
        self.marketingVersion = marketingVersion
        self.buildNumber = buildNumber
        self.minimumOSVersion = minimumOSVersion
        self.sizeBytes = sizeBytes
        self.sha256Digest = sha256Digest
        self.releaseChannel = releaseChannel
        self.releaseDate = releaseDate
        self.releaseNotes = releaseNotes
        self.isBeta = isBeta
    }

    public var formattedDisplayVersion: String {
        if let buildNumber, !buildNumber.isEmpty {
            return "\(marketingVersion) (\(buildNumber))"
        }
        return marketingVersion
    }
}

public struct AppOriginProvenance: Sendable, Codable, Hashable {
    public enum OriginKind: String, Sendable, Codable, Hashable, CaseIterable {
        case filesImport
        case httpsLink
        case altSource
        case appStoreCatalog
        case testFlightCatalog
        case restoredBackup
    }

    public var kind: OriginKind
    public var sourceID: String?
    public var sourceDomain: String?
    public var publisherName: String?
    public var accountID: String?
    public var acquiredAt: Date
    public var digestMatchesFeed: Bool?

    public init(
        kind: OriginKind,
        sourceID: String? = nil,
        sourceDomain: String? = nil,
        publisherName: String? = nil,
        accountID: String? = nil,
        acquiredAt: Date = Date(),
        digestMatchesFeed: Bool? = nil
    ) {
        self.kind = kind
        self.sourceID = sourceID
        self.sourceDomain = sourceDomain
        self.publisherName = publisherName
        self.accountID = accountID
        self.acquiredAt = acquiredAt
        self.digestMatchesFeed = digestMatchesFeed
    }
}

public struct AppRecord: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public var bundleIdentifier: String
    public var displayName: String
    public var copyKind: AppCopyKind
    public var version: AppVersionDescriptor
    public var origin: AppOriginProvenance
    public var isHostApp: Bool
    public var isHidden: Bool
    public var signingTeamID: String?
    public var signingCertificateFingerprint: String?
    public var effectiveExpiryDate: Date?
    public var lastVerifiedDate: Date?
    public var archiveRelativePath: String?
    public var iconRelativePath: String?
    public var iconAccentHex: String?
    public var embeddedExtensionBundleIDs: [String]
    public var isFairPlayEncrypted: Bool
    public var activeGuestContainerID: UUID?
    public var backupSnapshotID: UUID?
    public var notes: String?

    public init(
        id: UUID = UUID(),
        bundleIdentifier: String,
        displayName: String,
        copyKind: AppCopyKind,
        version: AppVersionDescriptor,
        origin: AppOriginProvenance,
        isHostApp: Bool = false,
        isHidden: Bool = false,
        signingTeamID: String? = nil,
        signingCertificateFingerprint: String? = nil,
        effectiveExpiryDate: Date? = nil,
        lastVerifiedDate: Date? = nil,
        archiveRelativePath: String? = nil,
        iconRelativePath: String? = nil,
        iconAccentHex: String? = nil,
        embeddedExtensionBundleIDs: [String] = [],
        isFairPlayEncrypted: Bool = false,
        activeGuestContainerID: UUID? = nil,
        backupSnapshotID: UUID? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.copyKind = copyKind
        self.version = version
        self.origin = origin
        self.isHostApp = isHostApp
        self.isHidden = isHidden
        self.signingTeamID = signingTeamID
        self.signingCertificateFingerprint = signingCertificateFingerprint
        self.effectiveExpiryDate = effectiveExpiryDate
        self.lastVerifiedDate = lastVerifiedDate
        self.archiveRelativePath = archiveRelativePath
        self.iconRelativePath = iconRelativePath
        self.iconAccentHex = iconAccentHex
        self.embeddedExtensionBundleIDs = embeddedExtensionBundleIDs
        self.isFairPlayEncrypted = isFairPlayEncrypted
        self.activeGuestContainerID = activeGuestContainerID
        self.backupSnapshotID = backupSnapshotID
        self.notes = notes
    }
}
