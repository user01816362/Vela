import CryptoKit
import Foundation
import VelaCore

private struct PersistedBackupSnapshotIndex: Sendable, Codable {
    let snapshots: [BackupManifest]
    let snapshotOrder: [UUID]
    let lastSuccessfulBackupAt: Date?
    let lastUnchangedCheckAt: Date?
}

/// Encrypted local backup coordinator with per-app recoverability previews, default exclusion
/// of credentials & device-bound pairing, format-version safety, reference-counted package
/// deduplication, and optional atomic disk persistence.
public actor EncryptedBackupEngine {
    public static let envelopeMagic = BackupEnvelopeCodec.envelopeMagic
    public static let currentFormatVersion = BackupEnvelopeCodec.currentFormatVersion
    public static let defaultPBKDF2Iterations = BackupEnvelopeCodec.defaultPBKDF2Iterations
    public static let snapshotsIndexRelativePath = "Backups/snapshots-index.json"
    public static let blobsDirectoryRelativePath = "Backups/Blobs"

    private let pbkdf2Iterations: UInt32
    private let fileStore: AtomicFileStore?
    private var snapshotsByID: [UUID: BackupManifest] = [:]
    private var deduplicatedPackageBlobs: [String: Data] = [:]
    private var snapshotOrder: [UUID] = []
    public private(set) var lastSuccessfulBackupAt: Date?
    public private(set) var lastUnchangedCheckAt: Date?

    public init(
        pbkdf2Iterations: UInt32 = BackupEnvelopeCodec.defaultPBKDF2Iterations,
        fileStore: AtomicFileStore? = nil
    ) {
        self.pbkdf2Iterations = max(BackupEnvelopeCodec.minimumPBKDF2Iterations, pbkdf2Iterations)
        self.fileStore = fileStore
    }

    /// Restores persisted local snapshot metadata and referenced deduplicated package blobs from disk.
    @discardableResult
    public func loadPersistedSnapshots() async throws -> [BackupManifest] {
        guard let fileStore else { return listSnapshots() }
        let loaded = try await fileStore.load(PersistedBackupSnapshotIndex.self, from: Self.snapshotsIndexRelativePath)
        guard let index = loaded.value else {
            snapshotsByID = [:]
            snapshotOrder = []
            deduplicatedPackageBlobs = [:]
            lastSuccessfulBackupAt = nil
            lastUnchangedCheckAt = nil
            return []
        }

        let byID = Dictionary(index.snapshots.map { ($0.snapshotID, $0) }, uniquingKeysWith: { _, latest in latest })
        var seen: Set<UUID> = []
        var ordered = index.snapshotOrder.filter { byID[$0] != nil && seen.insert($0).inserted }
        ordered.append(contentsOf: byID.values.filter { !seen.contains($0.snapshotID) }.sorted { $0.createdAt < $1.createdAt }.map(\.snapshotID))

        var referenced: Set<String> = []
        for manifest in byID.values { referenced.formUnion(manifest.referencedPackageDigests) }
        var restoredBlobs: [String: Data] = [:]
        for digest in referenced {
            if let blobPath = blobRelativePath(forDigest: digest),
               let data = try await fileStore.loadRawData(from: blobPath),
               sha256Hex(of: data) == digest.lowercased() {
                restoredBlobs[digest] = data
            }
        }

        snapshotsByID = byID
        snapshotOrder = ordered
        deduplicatedPackageBlobs = restoredBlobs
        lastSuccessfulBackupAt = index.lastSuccessfulBackupAt
        lastUnchangedCheckAt = index.lastUnchangedCheckAt
        return listSnapshots()
    }

    @discardableResult
    public func reloadFromDisk() async throws -> [BackupManifest] {
        try await loadPersistedSnapshots()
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
            let (recoverability, warning): (BackupAppRecoverability, String?) = if !hasData {
                (.appDataUnavailable, "App data for \(app.displayName) cannot be read for backup.")
            } else if hasPackage {
                (.packageIncluded, nil)
            } else if app.origin.kind == .altSource || app.origin.kind == .httpsLink {
                (.requiresSourceDownload, "Restoring \(app.displayName) requires downloading the package from its source again.")
            } else {
                (.originalFileNeeded, "Files-only import without an archived IPA: you will need the original IPA file to restore \(app.displayName).")
            }
            return BackupAppPreviewItem(
                appID: app.id, bundleIdentifier: app.bundleIdentifier, displayName: app.displayName,
                recoverability: recoverability, warning: warning,
                packageDigestSHA256: hasPackage ? digest : nil, estimatedBytes: app.version.sizeBytes ?? 0
            )
        }
    }

    /// Encrypts a backup payload bundle into an authenticated AES-GCM envelope.
    public nonisolated func encryptBackup(bundle: BackupPayloadBundle, password: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(bundle)

        var flags: UInt16 = 0
        if bundle.manifest.containsCredentials { flags |= 0x0001 }
        if bundle.manifest.containsDevicePairing { flags |= 0x0002 }

        return try BackupEnvelopeCodec.seal(
            plaintext: plaintext, password: password, flags: flags, iterations: pbkdf2Iterations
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
        let (formatVersion, plaintext) = try BackupEnvelopeCodec.open(archiveData: archiveData, password: password)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let bundle = try decoder.decode(BackupPayloadBundle.self, from: plaintext)

        let isDifferentDevice = bundle.manifest.sourceDeviceIDHash != targetDeviceIDHash
        let skipsPairing = !bundle.manifest.containsDevicePairing || isDifferentDevice
        let foreignTeamCount = activeTeamID.map { active in
            bundle.credentialTeamIDs.filter { $0 != active }.count
        } ?? bundle.credentialTeamIDs.count

        let previewItems = bundle.manifest.apps.map { entry in
            let warning: String? = switch entry.recoverability {
            case .packageIncluded: nil
            case .requiresSourceDownload: "Requires downloading package from its source."
            case .originalFileNeeded: "Original IPA file is required to restore."
            case .appDataUnavailable: "App data was unavailable when this backup was saved."
            }
            return BackupAppPreviewItem(
                appID: entry.appID, bundleIdentifier: entry.bundleIdentifier, displayName: entry.displayName,
                recoverability: entry.recoverability, warning: warning,
                packageDigestSHA256: entry.packageDigestSHA256, estimatedBytes: entry.version.sizeBytes ?? 0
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
    ) async throws -> BackupSnapshotCreationOutcome {
        let fingerprint = computeContentFingerprint(apps: apps)

        if let latestID = snapshotOrder.last,
           let latest = snapshotsByID[latestID],
           latest.contentFingerprint == fingerprint {
            lastUnchangedCheckAt = now
            try await persistIndex()
            return BackupSnapshotCreationOutcome(
                manifest: latest, wasUnchangedReuse: true,
                lastSuccessfulBackupAt: lastSuccessfulBackupAt ?? latest.createdAt,
                lastUnchangedCheckAt: now
            )
        }

        var referencedDigests: Set<String> = []
        var verifiedNewBlobs: [String: Data] = [:]
        for entry in apps {
            guard let digest = entry.packageDigestSHA256 else { continue }
            referencedDigests.insert(digest)
            if let blob = packagesByDigest[digest] {
                guard sha256Hex(of: blob) == digest.lowercased() else {
                    throw VelaError.archiveUnsafe(
                        stage: "backup_dedup",
                        summary: "Package digest mismatch while creating backup snapshot.",
                        code: "BACKUP_PACKAGE_DIGEST_MISMATCH"
                    )
                }
                verifiedNewBlobs[digest] = blob
            }
        }

        if let fileStore {
            for (digest, blob) in verifiedNewBlobs {
                guard let path = blobRelativePath(forDigest: digest) else {
                    throw VelaError.archiveUnsafe(
                        stage: "backup_persist",
                        summary: "Backup package digest is not a valid filename.",
                        code: "BACKUP_INVALID_DIGEST_FILENAME"
                    )
                }
                try await fileStore.saveRawData(blob, to: path)
            }
        }

        let manifest = BackupManifest(
            snapshotID: UUID(), formatVersion: Self.currentFormatVersion, createdAt: now,
            sourceDeviceIDHash: sourceDeviceIDHash, contentFingerprint: fingerprint,
            apps: apps, referencedPackageDigests: referencedDigests,
            containsCredentials: false, containsDevicePairing: false
        )

        var nextByID = snapshotsByID
        var nextOrder = snapshotOrder
        nextByID[manifest.snapshotID] = manifest
        nextOrder.append(manifest.snapshotID)

        // Prune old snapshots ONLY AFTER the new snapshot is validated and recorded!
        if let maxRetained = maxRetainedSnapshots, maxRetained >= 1 {
            while nextOrder.count > maxRetained {
                nextByID.removeValue(forKey: nextOrder.removeFirst())
            }
        }

        if let fileStore {
            let index = PersistedBackupSnapshotIndex(
                snapshots: nextOrder.compactMap { nextByID[$0] },
                snapshotOrder: nextOrder,
                lastSuccessfulBackupAt: now,
                lastUnchangedCheckAt: lastUnchangedCheckAt
            )
            try await fileStore.save(index, to: Self.snapshotsIndexRelativePath)
        }

        for (digest, blob) in verifiedNewBlobs { deduplicatedPackageBlobs[digest] = blob }
        snapshotsByID = nextByID
        snapshotOrder = nextOrder
        lastSuccessfulBackupAt = now
        if maxRetainedSnapshots != nil {
            await garbageCollectUnreferencedPackages()
        }

        return BackupSnapshotCreationOutcome(
            manifest: manifest, wasUnchangedReuse: false,
            lastSuccessfulBackupAt: now, lastUnchangedCheckAt: lastUnchangedCheckAt
        )
    }

    /// Deletes a snapshot and removes ONLY package blobs not referenced by any surviving snapshot.
    public func deleteSnapshot(id: UUID) async {
        snapshotsByID.removeValue(forKey: id)
        snapshotOrder.removeAll { $0 == id }
        try? await persistIndex()
        await garbageCollectUnreferencedPackages()
    }

    public func packageBlob(forDigest digest: String) async -> Data? {
        if let cached = deduplicatedPackageBlobs[digest] { return cached }
        guard let fileStore,
              snapshotsByID.values.contains(where: { $0.referencedPackageDigests.contains(digest) }),
              let path = blobRelativePath(forDigest: digest),
              let data = try? await fileStore.loadRawData(from: path),
              sha256Hex(of: data) == digest.lowercased() else {
            return nil
        }
        deduplicatedPackageBlobs[digest] = data
        return data
    }

    public func listSnapshots() -> [BackupManifest] {
        snapshotOrder.compactMap { snapshotsByID[$0] }
    }

    private func persistIndex() async throws {
        guard let fileStore else { return }
        let index = PersistedBackupSnapshotIndex(
            snapshots: listSnapshots(),
            snapshotOrder: snapshotOrder,
            lastSuccessfulBackupAt: lastSuccessfulBackupAt,
            lastUnchangedCheckAt: lastUnchangedCheckAt
        )
        try await fileStore.save(index, to: Self.snapshotsIndexRelativePath)
    }

    private func garbageCollectUnreferencedPackages() async {
        var stillReferenced: Set<String> = []
        for manifest in snapshotsByID.values { stillReferenced.formUnion(manifest.referencedPackageDigests) }
        let normalizedReferenced = Set(stillReferenced.map { $0.lowercased() })
        let evicted = deduplicatedPackageBlobs.keys.filter { !stillReferenced.contains($0) }
        deduplicatedPackageBlobs = deduplicatedPackageBlobs.filter { stillReferenced.contains($0.key) }

        guard let fileStore else { return }
        var pathsToRemove = Set(evicted.compactMap { blobRelativePath(forDigest: $0) })
        if let blobsDir = try? SafePath.resolve(relativePath: Self.blobsDirectoryRelativePath, inside: fileStore.rootDirectory).resolvedURL,
           let entries = try? FileManager.default.contentsOfDirectory(atPath: blobsDir.path) {
            for filename in entries where filename.hasSuffix(".bin") {
                if !normalizedReferenced.contains(String(filename.dropLast(4)).lowercased()) {
                    pathsToRemove.insert("\(Self.blobsDirectoryRelativePath)/\(filename)")
                }
            }
        }
        for path in pathsToRemove {
            _ = await fileStore.removeDisposableFile(at: path, preservedPreviousGoodFile: true)
        }
    }

    private func blobRelativePath(forDigest digest: String) -> String? {
        let normalized = digest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty, normalized.count <= 128,
              normalized.unicodeScalars.allSatisfy({
                  ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x61 && $0.value <= 0x66)
              }) else {
            return nil
        }
        return "\(Self.blobsDirectoryRelativePath)/\(normalized).bin"
    }

    private func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func computeContentFingerprint(apps: [BackupAppEntry]) -> String {
        let sorted = apps.sorted { $0.appID.uuidString < $1.appID.uuidString }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return sha256Hex(of: (try? encoder.encode(sorted)) ?? Data())
    }
}
