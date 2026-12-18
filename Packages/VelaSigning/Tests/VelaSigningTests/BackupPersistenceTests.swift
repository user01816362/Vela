import CryptoKit
import Foundation
import Testing
import VelaCore
@testable import VelaSigning

@Suite("EncryptedBackupEngine · Atomic Snapshot & Deduplicated Blob Persistence")
struct BackupPersistenceTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeEntry(
        bundleID: String,
        name: String,
        digest: String
    ) -> BackupAppEntry {
        let app = SigningTestFixtures.makeAppRecord(bundleID: bundleID, name: name, digest: digest)
        let stableOrigin = AppOriginProvenance(
            kind: app.origin.kind,
            sourceID: app.origin.sourceID,
            sourceDomain: app.origin.sourceDomain,
            publisherName: app.origin.publisherName,
            accountID: app.origin.accountID,
            acquiredAt: now,
            digestMatchesFeed: app.origin.digestMatchesFeed
        )
        return BackupAppEntry(
            appID: app.id,
            bundleIdentifier: app.bundleIdentifier,
            displayName: app.displayName,
            version: app.version,
            origin: stableOrigin,
            signingTeamID: "TEAM_PERSIST",
            recoverability: .packageIncluded,
            packageDigestSHA256: digest
        )
    }

    @Test("Persists snapshot index and deduplicated blobs across engine restarts and cleans unreferenced blobs on delete")
    func persistReloadAndGarbageCollectAcrossEngineInstances() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("vela-backup-persist-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let fileStore = AtomicFileStore(rootDirectory: tempDir)
        let engine1 = EncryptedBackupEngine(pbkdf2Iterations: 10_000, fileStore: fileStore)

        let sharedBlob = Data("EMBEDDED-IPA-SHARED-BYTES".utf8)
        let sharedDigest = sha256Hex(sharedBlob)
        let uniqueBlob = Data("EMBEDDED-IPA-UNIQUE-BYTES".utf8)
        let uniqueDigest = sha256Hex(uniqueBlob)

        let entry1 = makeEntry(bundleID: "com.example.alpha", name: "Alpha", digest: sharedDigest)
        let snap1 = try await engine1.recordDeduplicatedSnapshot(
            apps: [entry1],
            packagesByDigest: [sharedDigest: sharedBlob],
            sourceDeviceIDHash: "DEV_HASH_1",
            now: now
        )
        #expect(!snap1.wasUnchangedReuse)
        #expect(await fileStore.exists(at: EncryptedBackupEngine.snapshotsIndexRelativePath))
        #expect(await fileStore.exists(at: "\(EncryptedBackupEngine.blobsDirectoryRelativePath)/\(sharedDigest).bin"))

        // Unchanged check reuses snapshot and persists lastUnchangedCheckAt
        let unchangedAt = now.addingTimeInterval(300)
        let reused = try await engine1.recordDeduplicatedSnapshot(
            apps: [entry1],
            packagesByDigest: [sharedDigest: sharedBlob],
            sourceDeviceIDHash: "DEV_HASH_1",
            now: unchangedAt
        )
        #expect(reused.wasUnchangedReuse)

        // Brand-new engine instance pointing at the same directory restores snapshot metadata + blob
        let engine2 = EncryptedBackupEngine(
            pbkdf2Iterations: 10_000,
            fileStore: AtomicFileStore(rootDirectory: tempDir)
        )
        let restored = try await engine2.loadPersistedSnapshots()
        #expect(restored.count == 1)
        #expect(restored[0].snapshotID == snap1.manifest.snapshotID)
        #expect(restored[0].apps == [entry1])
        #expect(await engine2.lastSuccessfulBackupAt == now)
        #expect(await engine2.lastUnchangedCheckAt == unchangedAt)
        #expect(await engine2.packageBlob(forDigest: sharedDigest) == sharedBlob)

        // Add snapshot 2 sharing sharedDigest and adding uniqueDigest
        let entry2 = makeEntry(bundleID: "com.example.beta", name: "Beta", digest: uniqueDigest)
        let snap2 = try await engine2.recordDeduplicatedSnapshot(
            apps: [entry1, entry2],
            packagesByDigest: [sharedDigest: sharedBlob, uniqueDigest: uniqueBlob],
            sourceDeviceIDHash: "DEV_HASH_1",
            now: now.addingTimeInterval(600)
        )
        #expect(await fileStore.exists(at: "\(EncryptedBackupEngine.blobsDirectoryRelativePath)/\(uniqueDigest).bin"))

        // Deleting snap1 keeps sharedDigest on disk because snap2 still references it
        await engine2.deleteSnapshot(id: snap1.manifest.snapshotID)
        #expect(await fileStore.exists(at: "\(EncryptedBackupEngine.blobsDirectoryRelativePath)/\(sharedDigest).bin"))
        #expect(await engine2.packageBlob(forDigest: sharedDigest) == sharedBlob)

        // Fresh engine sees only snap2 with both referenced blobs intact
        let engine3 = EncryptedBackupEngine(
            pbkdf2Iterations: 10_000,
            fileStore: AtomicFileStore(rootDirectory: tempDir)
        )
        let afterFirstDelete = try await engine3.reloadFromDisk()
        #expect(afterFirstDelete.map(\.snapshotID) == [snap2.manifest.snapshotID])
        #expect(await engine3.packageBlob(forDigest: sharedDigest) == sharedBlob)
        #expect(await engine3.packageBlob(forDigest: uniqueDigest) == uniqueBlob)

        // Deleting snap2 removes persisted index entry AND garbage-collects both unreferenced blobs from disk
        await engine3.deleteSnapshot(id: snap2.manifest.snapshotID)
        #expect(await engine3.listSnapshots().isEmpty)
        #expect(await engine3.packageBlob(forDigest: sharedDigest) == nil)
        #expect(await engine3.packageBlob(forDigest: uniqueDigest) == nil)
        #expect(await fileStore.exists(at: "\(EncryptedBackupEngine.blobsDirectoryRelativePath)/\(sharedDigest).bin") == false)
        #expect(await fileStore.exists(at: "\(EncryptedBackupEngine.blobsDirectoryRelativePath)/\(uniqueDigest).bin") == false)

        let engine4 = EncryptedBackupEngine(
            pbkdf2Iterations: 10_000,
            fileStore: AtomicFileStore(rootDirectory: tempDir)
        )
        let afterAllDeleted = try await engine4.loadPersistedSnapshots()
        #expect(afterAllDeleted.isEmpty)
    }

    @Test("Pruning snapshots via maxRetainedSnapshots garbage-collects evicted blobs on disk")
    func pruningEvictsUnreferencedBlobsOnDisk() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("vela-backup-prune-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let fileStore = AtomicFileStore(rootDirectory: tempDir)
        let engine = EncryptedBackupEngine(pbkdf2Iterations: 10_000, fileStore: fileStore)

        let blobA = Data("PRUNE-BLOB-A".utf8)
        let digestA = sha256Hex(blobA)
        let blobB = Data("PRUNE-BLOB-B".utf8)
        let digestB = sha256Hex(blobB)

        _ = try await engine.recordDeduplicatedSnapshot(
            apps: [makeEntry(bundleID: "com.example.a", name: "AppA", digest: digestA)],
            packagesByDigest: [digestA: blobA],
            sourceDeviceIDHash: "DEV_HASH_1",
            maxRetainedSnapshots: 1,
            now: now
        )
        #expect(await fileStore.exists(at: "\(EncryptedBackupEngine.blobsDirectoryRelativePath)/\(digestA).bin"))

        let snapB = try await engine.recordDeduplicatedSnapshot(
            apps: [makeEntry(bundleID: "com.example.b", name: "AppB", digest: digestB)],
            packagesByDigest: [digestB: blobB],
            sourceDeviceIDHash: "DEV_HASH_1",
            maxRetainedSnapshots: 1,
            now: now.addingTimeInterval(60)
        )

        #expect(await fileStore.exists(at: "\(EncryptedBackupEngine.blobsDirectoryRelativePath)/\(digestA).bin") == false)
        #expect(await fileStore.exists(at: "\(EncryptedBackupEngine.blobsDirectoryRelativePath)/\(digestB).bin"))

        let reloaded = EncryptedBackupEngine(pbkdf2Iterations: 10_000, fileStore: AtomicFileStore(rootDirectory: tempDir))
        let snapshots = try await reloaded.loadPersistedSnapshots()
        #expect(snapshots.map(\.snapshotID) == [snapB.manifest.snapshotID])
        #expect(await reloaded.packageBlob(forDigest: digestA) == nil)
        #expect(await reloaded.packageBlob(forDigest: digestB) == blobB)
    }
}
