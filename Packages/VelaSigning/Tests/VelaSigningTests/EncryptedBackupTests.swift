import CryptoKit
import Foundation
import Testing
import VelaCore
@testable import VelaSigning

@Suite("EncryptedBackupEngine · AES-GCM, PBKDF2, Format Guard, and Deduplication")
struct EncryptedBackupTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Backup preview warns on Files-only imports without archived IPA and categorizes all states")
    func backupRecoverabilityPreview() {
        let engine = EncryptedBackupEngine(pbkdf2Iterations: 10_000)
        let digest = "deadbeef"

        let filesOnly = SigningTestFixtures.makeAppRecord(
            bundleID: "com.example.filesonly",
            name: "FilesOnly",
            digest: nil,
            originKind: .filesImport
        )
        let sourceApp = SigningTestFixtures.makeAppRecord(
            bundleID: "com.example.source",
            name: "SourceApp",
            digest: nil,
            originKind: .altSource
        )
        let archived = SigningTestFixtures.makeAppRecord(
            bundleID: "com.example.archived",
            name: "Archived",
            digest: digest,
            originKind: .filesImport
        )
        let unreadableData = SigningTestFixtures.makeAppRecord(
            bundleID: "com.example.locked",
            name: "LockedApp",
            digest: digest,
            originKind: .filesImport
        )

        let items = engine.previewBackup(
            for: [filesOnly, sourceApp, archived, unreadableData],
            availablePackageDigests: [digest],
            appDataAvailableByID: [unreadableData.id: false]
        )

        #expect(items[0].recoverability == .originalFileNeeded)
        #expect(items[0].warning != nil)
        #expect(items[1].recoverability == .requiresSourceDownload)
        #expect(items[2].recoverability == .packageIncluded)
        #expect(items[2].warning == nil)
        #expect(items[3].recoverability == .appDataUnavailable)
    }

    @Test("AES-GCM + PBKDF2 round-trip rejects newer formats, preserves archive on wrong password, skips cross-device pairing, and deduplicates safely")
    func encryptDecryptFormatGuardAndDeduplication() async throws {
        let engine = EncryptedBackupEngine(pbkdf2Iterations: 10_000)
        let sharedPkg = Data("SHARED-IPA-BINARY-CONTENT".utf8)
        let sharedDigest = SHA256.hash(data: sharedPkg).map { String(format: "%02x", $0) }.joined()

        let app1 = SigningTestFixtures.makeAppRecord(bundleID: "com.example.one", name: "One", digest: sharedDigest)
        let app2 = SigningTestFixtures.makeAppRecord(bundleID: "com.example.two", name: "Two", digest: sharedDigest)

        let entry1 = BackupAppEntry(
            appID: app1.id,
            bundleIdentifier: app1.bundleIdentifier,
            displayName: app1.displayName,
            version: app1.version,
            origin: app1.origin,
            signingTeamID: "TEAM_A",
            recoverability: .packageIncluded,
            packageDigestSHA256: sharedDigest
        )
        let manifest = BackupManifest(
            sourceDeviceIDHash: "DEVICE_1_HASH",
            contentFingerprint: "fp-1",
            apps: [entry1],
            referencedPackageDigests: [sharedDigest],
            containsCredentials: false,
            containsDevicePairing: false
        )
        let bundle = BackupPayloadBundle(
            manifest: manifest,
            appDataBlobs: [app1.id: Data("user-docs".utf8)],
            embeddedPackagesByDigest: [sharedDigest: sharedPkg],
            credentialTeamIDs: ["TEAM_FOREIGN"]
        )

        let encrypted = try engine.encryptBackup(bundle: bundle, password: "correct-horse-battery")
        let encryptedCopy = Data(encrypted)

        // Wrong password leaves original encrypted archive completely untouched
        do {
            _ = try engine.decryptAndPreviewRestore(
                archiveData: encrypted,
                password: "wrong-password",
                targetDeviceIDHash: "DEVICE_2_HASH",
                activeTeamID: "TEAM_A"
            )
            Issue.record("Expected wrong password error")
        } catch let error as VelaError {
            #expect(error.technicalCode == "BACKUP_WRONG_PASSWORD")
        }
        #expect(encrypted == encryptedCopy)

        // Newer unsupported format version (v2) rejected BEFORE any decryption or mutation
        var futureFormat = Data(encrypted)
        futureFormat[8] = 2
        futureFormat[9] = 0
        do {
            _ = try engine.decryptAndPreviewRestore(
                archiveData: futureFormat,
                password: "correct-horse-battery",
                targetDeviceIDHash: "DEVICE_1_HASH"
            )
            Issue.record("Expected unsupported format version error")
        } catch let error as VelaError {
            #expect(error.technicalCode == "BACKUP_UNSUPPORTED_VERSION")
        }

        // Valid restore on a different device skips device-bound pairing and foreign-team credentials
        let (restorePreview, restoredBundle) = try engine.decryptAndPreviewRestore(
            archiveData: encrypted,
            password: "correct-horse-battery",
            targetDeviceIDHash: "DEVICE_2_HASH",
            activeTeamID: "TEAM_A"
        )
        #expect(restorePreview.skipsDeviceBoundPairing)
        #expect(restorePreview.excludesCredentials)
        #expect(restorePreview.skippedForeignTeamCredentialsCount == 1)
        #expect(restoredBundle.appDataBlobs[app1.id] == Data("user-docs".utf8))

        // Deduplication: unchanged check retains prior snapshot and tracks lastUnchangedCheckAt separately
        let snap1 = try await engine.recordDeduplicatedSnapshot(
            apps: [entry1],
            packagesByDigest: [sharedDigest: sharedPkg],
            sourceDeviceIDHash: "DEVICE_1_HASH",
            now: now
        )
        #expect(!snap1.wasUnchangedReuse)

        let unchanged = try await engine.recordDeduplicatedSnapshot(
            apps: [entry1],
            packagesByDigest: [sharedDigest: sharedPkg],
            sourceDeviceIDHash: "DEVICE_1_HASH",
            now: now.addingTimeInterval(600)
        )
        #expect(unchanged.wasUnchangedReuse)
        #expect(unchanged.manifest.snapshotID == snap1.manifest.snapshotID)
        #expect(unchanged.lastUnchangedCheckAt == now.addingTimeInterval(600))

        // Two snapshots sharing one package -> deleting snap1 preserves package for snap2 offline restore!
        let entry2 = BackupAppEntry(
            appID: app2.id,
            bundleIdentifier: app2.bundleIdentifier,
            displayName: app2.displayName,
            version: app2.version,
            origin: app2.origin,
            recoverability: .packageIncluded,
            packageDigestSHA256: sharedDigest
        )
        let snap2 = try await engine.recordDeduplicatedSnapshot(
            apps: [entry1, entry2],
            packagesByDigest: [sharedDigest: sharedPkg],
            sourceDeviceIDHash: "DEVICE_1_HASH",
            now: now.addingTimeInterval(1200)
        )
        #expect(snap2.manifest.snapshotID != snap1.manifest.snapshotID)

        await engine.deleteSnapshot(id: snap1.manifest.snapshotID)
        #expect(await engine.packageBlob(forDigest: sharedDigest) == sharedPkg)

        await engine.deleteSnapshot(id: snap2.manifest.snapshotID)
        #expect(await engine.packageBlob(forDigest: sharedDigest) == nil)
    }
}
