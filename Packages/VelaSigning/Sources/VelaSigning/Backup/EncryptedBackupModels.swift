import Foundation
import VelaCore

public enum BackupAppRecoverability: String, Sendable, Codable, Hashable, CaseIterable {
    case packageIncluded
    case requiresSourceDownload
    case originalFileNeeded
    case appDataUnavailable
}

public struct BackupAppPreviewItem: Identifiable, Sendable, Codable, Hashable {
    public var id: UUID { appID }
    public let appID: UUID
    public let bundleIdentifier: String
    public let displayName: String
    public let recoverability: BackupAppRecoverability
    public let warning: String?
    public let packageDigestSHA256: String?
    public let estimatedBytes: Int64

    public init(
        appID: UUID,
        bundleIdentifier: String,
        displayName: String,
        recoverability: BackupAppRecoverability,
        warning: String? = nil,
        packageDigestSHA256: String? = nil,
        estimatedBytes: Int64 = 0
    ) {
        self.appID = appID
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.recoverability = recoverability
        self.warning = warning
        self.packageDigestSHA256 = packageDigestSHA256
        self.estimatedBytes = estimatedBytes
    }
}

public struct BackupAppEntry: Identifiable, Sendable, Codable, Hashable {
    public var id: UUID { appID }
    public let appID: UUID
    public let bundleIdentifier: String
    public let displayName: String
    public let version: AppVersionDescriptor
    public let origin: AppOriginProvenance
    public let signingTeamID: String?
    public let recoverability: BackupAppRecoverability
    public let packageDigestSHA256: String?
    public let dataFileHashes: [String: String]

    public init(
        appID: UUID,
        bundleIdentifier: String,
        displayName: String,
        version: AppVersionDescriptor,
        origin: AppOriginProvenance,
        signingTeamID: String? = nil,
        recoverability: BackupAppRecoverability,
        packageDigestSHA256: String? = nil,
        dataFileHashes: [String: String] = [:]
    ) {
        self.appID = appID
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.origin = origin
        self.signingTeamID = signingTeamID
        self.recoverability = recoverability
        self.packageDigestSHA256 = packageDigestSHA256
        self.dataFileHashes = dataFileHashes
    }
}

public struct BackupManifest: Identifiable, Sendable, Codable, Hashable {
    public var id: UUID { snapshotID }
    public let snapshotID: UUID
    public let formatVersion: UInt16
    public let createdAt: Date
    public let sourceDeviceIDHash: String
    public let contentFingerprint: String
    public let apps: [BackupAppEntry]
    public let referencedPackageDigests: Set<String>
    public let containsCredentials: Bool
    public let containsDevicePairing: Bool

    public init(
        snapshotID: UUID = UUID(),
        formatVersion: UInt16 = 1,
        createdAt: Date = Date(),
        sourceDeviceIDHash: String,
        contentFingerprint: String,
        apps: [BackupAppEntry],
        referencedPackageDigests: Set<String>,
        containsCredentials: Bool = false,
        containsDevicePairing: Bool = false
    ) {
        self.snapshotID = snapshotID
        self.formatVersion = formatVersion
        self.createdAt = createdAt
        self.sourceDeviceIDHash = sourceDeviceIDHash
        self.contentFingerprint = contentFingerprint
        self.apps = apps
        self.referencedPackageDigests = referencedPackageDigests
        self.containsCredentials = containsCredentials
        self.containsDevicePairing = containsDevicePairing
    }
}

public struct BackupPayloadBundle: Sendable, Codable, Hashable {
    public let manifest: BackupManifest
    public let appDataBlobs: [UUID: Data]
    public let embeddedPackagesByDigest: [String: Data]
    public let credentialTeamIDs: [String]
    public let hasDevicePairingBlob: Bool

    public init(
        manifest: BackupManifest,
        appDataBlobs: [UUID: Data] = [:],
        embeddedPackagesByDigest: [String: Data] = [:],
        credentialTeamIDs: [String] = [],
        hasDevicePairingBlob: Bool = false
    ) {
        self.manifest = manifest
        self.appDataBlobs = appDataBlobs
        self.embeddedPackagesByDigest = embeddedPackagesByDigest
        self.credentialTeamIDs = credentialTeamIDs
        self.hasDevicePairingBlob = hasDevicePairingBlob
    }
}

public struct BackupRestorePreview: Sendable, Codable, Hashable {
    public let formatVersion: UInt16
    public let createdAt: Date
    public let sourceDeviceIDHash: String
    public let items: [BackupAppPreviewItem]
    public let excludesCredentials: Bool
    public let skipsDeviceBoundPairing: Bool
    public let skippedForeignTeamCredentialsCount: Int

    public init(
        formatVersion: UInt16,
        createdAt: Date,
        sourceDeviceIDHash: String,
        items: [BackupAppPreviewItem],
        excludesCredentials: Bool,
        skipsDeviceBoundPairing: Bool,
        skippedForeignTeamCredentialsCount: Int
    ) {
        self.formatVersion = formatVersion
        self.createdAt = createdAt
        self.sourceDeviceIDHash = sourceDeviceIDHash
        self.items = items
        self.excludesCredentials = excludesCredentials
        self.skipsDeviceBoundPairing = skipsDeviceBoundPairing
        self.skippedForeignTeamCredentialsCount = skippedForeignTeamCredentialsCount
    }
}

public struct BackupSnapshotCreationOutcome: Sendable, Codable, Hashable {
    public let manifest: BackupManifest
    public let wasUnchangedReuse: Bool
    public let lastSuccessfulBackupAt: Date
    public let lastUnchangedCheckAt: Date?

    public init(
        manifest: BackupManifest,
        wasUnchangedReuse: Bool,
        lastSuccessfulBackupAt: Date,
        lastUnchangedCheckAt: Date?
    ) {
        self.manifest = manifest
        self.wasUnchangedReuse = wasUnchangedReuse
        self.lastSuccessfulBackupAt = lastSuccessfulBackupAt
        self.lastUnchangedCheckAt = lastUnchangedCheckAt
    }
}
