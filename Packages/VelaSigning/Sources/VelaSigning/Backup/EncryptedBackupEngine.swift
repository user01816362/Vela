import CryptoKit
import Foundation
import VelaCore

/// Encrypted local backup coordinator with per-app recoverability previews,
/// default exclusion of credentials & device-bound pairing, format-version safety,
/// and reference-counted package deduplication across snapshots.
public actor EncryptedBackupEngine {
    public static let envelopeMagic = BackupEnvelopeCodec.envelopeMagic
    public static let currentFormatVersion = BackupEnvelopeCodec.currentFormatVersion
    public static let defaultPBKDF2Iterations = BackupEnvelopeCodec.defaultPBKDF2Iterations

    private let pbkdf2Iterations: UInt32
    private var snapshotsByID: [UUID: BackupManifest] = [:]
    private var deduplicatedPackageBlobs: [String: Data] = [:]
    private var snapshotOrder: [UUID] = []
    public private(set) var lastSuccessfulBackupAt: Date?
    public private(set) var lastUnchangedCheckAt: Date?

    public init(pbkdf2Iterations: UInt32 = BackupEnvelopeCodec.defaultPBKDF2Iterations) {
        self.pbkdf2Iterations = max(BackupEnvelopeCodec.minimumPBKDF2Iterations, pbkdf2Iterations)
    }

    /// Previews per-app recoverability BEFORE backup creation, explicitly warning about
    /// Files-only imports without an archived IPA (Zeus V12/V16/V19).
    public nonisolated func previewBackup(
        for apps: [AppRecord],
        availablePackageDigests: Set<String>,
        appDataAvailableByID: [UUID: Bool] = [:]
    ) -> [BackupAppPreviewItem] {
        apps.map { app in
            let digest = app.version.sha256Digest
            let hasPackage = digest.map { availablePackageDigests.contains($0) } ?? false
            let hasData = appDataAvailableByID[app.id] ?? true

            let recoverability: BackupAppRecoverability
            let warning: String?

            if !hasData {
                recoverability = .appDataUnavailable
                warning = "App data for \(app.displayName) cannot be read for backup."
            } else if hasPackage {
                recoverability = .packageIncluded
                warning = nil
            } else if app.origin.kind == .altSource || app.origin.kind == .httpsLink {
                recoverability = .requiresSourceDownload
                warning = "Restoring \(app.displayName) requires downloading the package from its source again."
            } else {
                recoverability = .originalFileNeeded
                warning = "Files-only import without an archived IPA: you will need the original IPA file to restore \(app.displayName)."
            }

            return BackupAppPreviewItem(
                appID: app.id,
                bundleIdentifier: app.bundleIdentifier,
                displayName: app.displayName,
                recoverability: recoverability,
                warning: warning,
                packageDigestSHA256: hasPackage ? digest : nil,
                estimatedBytes: app.version.sizeBytes ?? 0
            )
        }
    }

    /// Encrypts a backup payload bundle into an authenticated AES-GCM envelope.
    public nonisolated func encryptBackup(
        bundle: BackupPayloadBundle,
        password: String
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(bundle)

        var flags: UInt16 = 0
        if bundle.manifest.containsCredentials { flags |= 0x0001 }
        if bundle.manifest.containsDevicePairing { flags |= 0x0002 }

        return try BackupEnvelopeCodec.seal(
            plaintext: plaintext,
            password: password,
            flags: flags,
            iterations: pbkdf2Iterations
        )
    }

    /// Validates format header BEFORE KDF or any mutation, decrypts safely, skips device-bound pairing
    /// on a different device, and protects credentials belonging to a different team.
    public nonisolated func decryptAndPreviewRestore(
        archiveData: Data,
        password: String,
        targetDeviceIDHash: String,
        activeTeamID: String? = nil
    ) throws -> (preview: BackupRestorePreview, bundle: BackupPayloadBundle) {
        let (formatVersion, plaintext) = try BackupEnvelopeCodec.open(
            archiveData: archiveData,
            password: password
        )

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let bundle = try decoder.decode(BackupPayloadBundle.self, from: plaintext)

        let isDifferentDevice = bundle.manifest.sourceDeviceIDHash != targetDeviceIDHash
        let skipsPairing = !bundle.manifest.containsDevicePairing || isDifferentDevice
        let foreignTeamCount: Int
        if let activeTeamID {
            foreignTeamCount = bundle.credentialTeamIDs.filter { $0 != activeTeamID }.count
        } else {
            foreignTeamCount = bundle.credentialTeamIDs.count
        }

        let previewItems = bundle.manifest.apps.map { entry in
            let warning: String?
            switch entry.recoverability {
            case .packageIncluded: warning = nil
            case .requiresSourceDownload: warning = "Requires downloading package from its source."
            case .originalFileNeeded: warning = "Original IPA file is required to restore."
            case .appDataUnavailable: warning = "App data was unavailable when this backup was saved."
            }
            return BackupAppPreviewItem(
                appID: entry.appID,
                bundleIdentifier: entry.bundleIdentifier,
                displayName: entry.displayName,
                recoverability: entry.recoverability,
                warning: warning,
                packageDigestSHA256: entry.packageDigestSHA256,
                estimatedBytes: entry.version.sizeBytes ?? 0
            )
        }

        let preview = BackupRestorePreview(
            formatVersion: formatVersion,
            createdAt: bundle.manifest.createdAt,
            sourceDeviceIDHash: bundle.manifest.sourceDeviceIDHash,
            items: previewItems,
            excludesCredentials: !bundle.manifest.containsCredentials || foreignTeamCount > 0,
            skipsDeviceBoundPairing: skipsPairing,
            skippedForeignTeamCredentialsCount: foreignTeamCount
        )
        return (preview, bundle)
    }

    /// Records a deduplicated snapshot; if content fingerprint matches the latest snapshot,
    /// retains the previous snapshot and stamps `lastUnchangedCheckAt` separately.
    public func recordDeduplicatedSnapshot(
        apps: [BackupAppEntry],
        packagesByDigest: [String: Data],
        sourceDeviceIDHash: String,
        maxRetainedSnapshots: Int? = nil,
        now: Date = Date()
    ) throws -> BackupSnapshotCreationOutcome {
        let fingerprint = computeContentFingerprint(apps: apps)

        if let latestID = snapshotOrder.last,
           let latest = snapshotsByID[latestID],
           latest.contentFingerprint == fingerprint {
            lastUnchangedCheckAt = now
            return BackupSnapshotCreationOutcome(
                manifest: latest,
                wasUnchangedReuse: true,
                lastSuccessfulBackupAt: lastSuccessfulBackupAt ?? latest.createdAt,
                lastUnchangedCheckAt: now
            )
        }

        var referencedDigests: Set<String> = []
        for entry in apps {
            if let digest = entry.packageDigestSHA256 {
                referencedDigests.insert(digest)
                if let blob = packagesByDigest[digest] {
                    let actual = SHA256.hash(data: blob).map { String(format: "%02x", $0) }.joined()
                    guard actual == digest else {
                        throw VelaError.archiveUnsafe(
                            stage: "backup_dedup",
                            summary: "Package digest mismatch while creating backup snapshot.",
                            code: "BACKUP_PACKAGE_DIGEST_MISMATCH"
                        )
                    }
                    deduplicatedPackageBlobs[digest] = blob
                }
            }
        }

        let manifest = BackupManifest(
            snapshotID: UUID(),
            formatVersion: Self.currentFormatVersion,
            createdAt: now,
            sourceDeviceIDHash: sourceDeviceIDHash,
            contentFingerprint: fingerprint,
            apps: apps,
            referencedPackageDigests: referencedDigests,
            containsCredentials: false,
            containsDevicePairing: false
        )

        snapshotsByID[manifest.snapshotID] = manifest
        snapshotOrder.append(manifest.snapshotID)
        lastSuccessfulBackupAt = now

        // Prune old snapshots ONLY AFTER the new snapshot is validated and recorded!
        if let maxRetained = maxRetainedSnapshots, maxRetained >= 1 {
            while snapshotOrder.count > maxRetained {
                let oldest = snapshotOrder.removeFirst()
                snapshotsByID.removeValue(forKey: oldest)
            }
            garbageCollectUnreferencedPackages()
        }

        return BackupSnapshotCreationOutcome(
            manifest: manifest,
            wasUnchangedReuse: false,
            lastSuccessfulBackupAt: now,
            lastUnchangedCheckAt: lastUnchangedCheckAt
        )
    }

    /// Deletes a snapshot and removes ONLY package blobs not referenced by any surviving snapshot.
    public func deleteSnapshot(id: UUID) {
        snapshotsByID.removeValue(forKey: id)
        snapshotOrder.removeAll { $0 == id }
        garbageCollectUnreferencedPackages()
    }

    public func packageBlob(forDigest digest: String) -> Data? {
        deduplicatedPackageBlobs[digest]
    }

    public func listSnapshots() -> [BackupManifest] {
        snapshotOrder.compactMap { snapshotsByID[$0] }
    }

    private func garbageCollectUnreferencedPackages() {
        var stillReferenced: Set<String> = []
        for manifest in snapshotsByID.values {
            stillReferenced.formUnion(manifest.referencedPackageDigests)
        }
        deduplicatedPackageBlobs = deduplicatedPackageBlobs.filter { stillReferenced.contains($0.key) }
    }

    private func computeContentFingerprint(apps: [BackupAppEntry]) -> String {
        let sorted = apps.sorted { $0.appID.uuidString < $1.appID.uuidString }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = (try? encoder.encode(sorted)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
