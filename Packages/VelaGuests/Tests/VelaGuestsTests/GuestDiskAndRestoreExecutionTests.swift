import CryptoKit
import Foundation
import Testing
import VelaCore
@testable import VelaGuests

private struct ClearedCredentialEvent: Sendable, Equatable {
    let appID: String
    let containerID: UUID
}

private actor CredentialClearRecorder {
    private(set) var cleared: [ClearedCredentialEvent] = []

    func record(appID: String, containerID: UUID) {
        cleared.append(ClearedCredentialEvent(appID: appID, containerID: containerID))
    }

    func entries() -> [ClearedCredentialEvent] {
        cleared
    }
}

@Suite("VelaGuests · Real Disk Execution, Bookmark Resolution, Restore, and Unlinked Recovery")
struct GuestDiskAndRestoreExecutionTests {
    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test("Internal containers execute real resetAppData, clearSavedSignIns, and deleteContainer on disk")
    func internalContainerDiskExecutionAndCredentialClearance() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-guest-disk-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let recorder = CredentialClearRecorder()
        let fileStore = AtomicFileStore(rootDirectory: root)
        let store = GuestContainerStore(
            fileStore: fileStore,
            credentialClearer: { appID, containerID in
                await recorder.record(appID: appID, containerID: containerID)
            }
        )

        let appID = UUID()
        let container = await store.ensureDefaultContainer(for: appID)

        // SafePath-validated containerDirectoryURL rejects traversal
        #expect(store.containerDirectoryURL(appID: "../../etc", containerID: container.id) == nil)
        #expect(store.containerDirectoryURL(appID: "a/b", containerID: container.id) == nil)

        let dirURL = try #require(store.containerDirectoryURL(appID: appID.uuidString, containerID: container.id))
        #expect(fm.fileExists(atPath: dirURL.path))

        let docsURL = dirURL.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: docsURL, withIntermediateDirectories: true)
        let saveFile = docsURL.appendingPathComponent("save.dat")
        try Data("player-save-v1".utf8).write(to: saveFile)
        #expect(fm.fileExists(atPath: saveFile.path))

        // .resetAppData deletes internal files and recreates empty container directory without clearing sign-ins
        _ = try await store.executeAction(.resetAppData, on: container.id)
        #expect(!fm.fileExists(atPath: saveFile.path))
        #expect(fm.fileExists(atPath: dirURL.path))
        #expect((try fm.contentsOfDirectory(atPath: dirURL.path)).isEmpty)
        #expect(await recorder.entries().isEmpty)

        // .clearSavedSignIns invokes credentialClearer without deleting documents
        let keptFile = dirURL.appendingPathComponent("notes.txt")
        try Data("keep-me".utf8).write(to: keptFile)
        _ = try await store.executeAction(.clearSavedSignIns, on: container.id)
        #expect(fm.fileExists(atPath: keptFile.path))
        let clearedAfterSignInReset = await recorder.entries()
        #expect(clearedAfterSignInReset.count == 1)
        #expect(clearedAfterSignInReset[0].appID == appID.uuidString)
        #expect(clearedAfterSignInReset[0].containerID == container.id)

        // .deleteContainer removes local directory completely and clears sign-ins
        _ = try await store.executeAction(.deleteContainer, on: container.id)
        #expect(!fm.fileExists(atPath: dirURL.path))
        #expect(await store.container(id: container.id) == nil)
        #expect(await recorder.entries().count == 2)
    }

    @Test("External linked folders resolve real bookmarks, delete only .bookmark files on detach/delete, and NEVER delete external files")
    func externalFolderBookmarkResolutionAndNonDestructiveActions() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-guest-ext-\(UUID().uuidString)")
        let storeRoot = root.appendingPathComponent("VelaData", isDirectory: true)
        let externalDir = root.appendingPathComponent("UserCloudFolder", isDirectory: true)
        let vanishingDir = root.appendingPathComponent("TemporaryDrive", isDirectory: true)
        try fm.createDirectory(at: storeRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: externalDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: vanishingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let importantFile = externalDir.appendingPathComponent("important.txt")
        let importantBytes = Data("DO-NOT-DELETE-USER-DATA".utf8)
        try importantBytes.write(to: importantFile)

        let bookmarkData1 = try externalDir.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let hash1 = sha256Hex(bookmarkData1)
        let bookmarkPath1 = "Guests/Bookmarks/\(hash1).bookmark"

        let fileStore = AtomicFileStore(rootDirectory: storeRoot)
        try await fileStore.saveRawData(bookmarkData1, to: bookmarkPath1)

        // Store with fileStore automatically uses FileSystemExternalFolderAccessibilityChecker
        let store = GuestContainerStore(fileStore: fileStore)
        let appID = UUID()
        let extContainer1 = try await store.createContainer(
            for: appID,
            name: "Cloud Work",
            storageLocation: .externalLinkedFolder(bookmarkHash: hash1, displayProvider: "iCloud Drive")
        )

        // Real bookmark resolves as .ready
        if case .ready(let found) = await store.resolveForLaunch(containerID: extContainer1.id) {
            #expect(found.id == extContainer1.id)
        } else {
            Issue.record("Expected valid real bookmark on disk to resolve as ready.")
        }

        // DefaultExternalFolderAccessibilityChecker with rootDirectory or bookmarkResolver also works cleanly
        let rootChecker = DefaultExternalFolderAccessibilityChecker(rootDirectory: storeRoot)
        #expect(await rootChecker.isExternalFolderAccessible(bookmarkHash: hash1))
        #expect(await rootChecker.isExternalFolderAccessible(bookmarkHash: "missing-hash") == false)
        let closureChecker = DefaultExternalFolderAccessibilityChecker(bookmarkResolver: { $0 == hash1 })
        #expect(await closureChecker.isExternalFolderAccessible(bookmarkHash: hash1))
        #expect(await closureChecker.isExternalFolderAccessible(bookmarkHash: "other") == false)

        // .resetAppData on external container NEVER deletes user's external files
        _ = try await store.executeAction(.resetAppData, on: extContainer1.id)
        #expect(try Data(contentsOf: importantFile) == importantBytes)

        // .detach deletes ONLY the saved .bookmark file and NEVER the external folder
        _ = try await store.executeAction(.detach, on: extContainer1.id)
        #expect(await fileStore.exists(at: bookmarkPath1) == false)
        #expect(fm.fileExists(atPath: externalDir.path))
        #expect(try Data(contentsOf: importantFile) == importantBytes)

        // .deleteContainer on external container also deletes ONLY the saved .bookmark file, NEVER external files
        let hash2 = "\(hash1)_copy"
        let bookmarkPath2 = "Guests/Bookmarks/\(hash2).bookmark"
        try await fileStore.saveRawData(bookmarkData1, to: bookmarkPath2)
        let extContainer2 = try await store.createContainer(
            for: appID,
            name: "Cloud Copy",
            storageLocation: .externalLinkedFolder(bookmarkHash: hash2, displayProvider: "Files")
        )
        _ = try await store.executeAction(.deleteContainer, on: extContainer2.id)
        #expect(await fileStore.exists(at: bookmarkPath2) == false)
        #expect(fm.fileExists(atPath: externalDir.path))
        #expect(try Data(contentsOf: importantFile) == importantBytes)

        // Removing the external folder on disk causes resolveForLaunch to report .missingLocation
        let vanishData = try vanishingDir.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let vanishHash = sha256Hex(vanishData)
        try await fileStore.saveRawData(vanishData, to: "Guests/Bookmarks/\(vanishHash).bookmark")
        let vanishContainer = try await store.createContainer(
            for: appID,
            name: "Vanishing",
            storageLocation: .externalLinkedFolder(bookmarkHash: vanishHash, displayProvider: "USB Drive")
        )
        try fm.removeItem(at: vanishingDir)

        if case .missingLocation(let missingID, _, _, _, _) = await store.resolveForLaunch(containerID: vanishContainer.id) {
            #expect(missingID == vanishContainer.id)
        } else {
            Issue.record("Deleted external folder must resolve as missingLocation.")
        }
    }

    @Test("restoreContainer preserves immutable UUID, creates internal directory, and refuses overwriting a session-locked container")
    func restoreContainerPreservesUUIDAndRespectsSessionLock() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-guest-restore-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let fileStore = AtomicFileStore(rootDirectory: root)
        let store = GuestContainerStore(fileStore: fileStore)
        let appID = UUID()
        let fixedID = UUID()
        let relPath = "Guests/\(appID.uuidString)/Containers/\(fixedID.uuidString)"

        let restoredInput = GuestContainer(
            id: fixedID,
            appID: appID,
            name: "Restored Studio",
            storageLocation: .onThisDevice(relativePath: relPath),
            isDefault: false
        )
        let restored = try await store.restoreContainer(restoredInput, makeActive: true)
        #expect(restored.id == fixedID)
        #expect(await store.activeSelection(for: appID)?.id == fixedID)

        let expectedDir = try #require(store.containerDirectoryURL(appID: appID, containerID: fixedID))
        #expect(fm.fileExists(atPath: expectedDir.path))

        // Lock active session -> restoreContainer with same UUID MUST fail and leave locked container untouched
        await store.setSessionLock(true, for: fixedID)
        let overwriteAttempt = GuestContainer(
            id: fixedID,
            appID: appID,
            name: "Conflicting Restore",
            storageLocation: .onThisDevice(relativePath: relPath)
        )
        do {
            _ = try await store.restoreContainer(overwriteAttempt, makeActive: true)
            Issue.record("Expected restoreContainer to throw when target container is session-locked.")
        } catch let error as VelaError {
            #expect(error.technicalCode == "CONTAINER_LOCKED_BY_ACTIVE_SESSION")
        }
        #expect(await store.container(id: fixedID)?.name == "Restored Studio")

        // Persisted across reload
        let reloaded = GuestContainerStore(fileStore: fileStore)
        await reloaded.loadPersisted()
        #expect(await reloaded.container(id: fixedID)?.name == "Restored Studio")
    }

    @Test("GuestVersionManager deletes version files on disk while preserving containers, scans real orphaned folders, and copies files during stageUnlinkedRecovery")
    func versionDeletionDiskCleanupOrphanScanAndRecoveryCopy() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-guest-verdisk-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let fileStore = AtomicFileStore(rootDirectory: root)
        let manager = GuestVersionManager(fileStore: fileStore)

        let knownAppID = UUID()
        let containerID = UUID()
        let versionRelPath = "Guests/\(knownAppID.uuidString)/Versions/v21"
        let versionDir = root.appendingPathComponent(versionRelPath, isDirectory: true)
        let containerDir = root.appendingPathComponent("Guests/\(knownAppID.uuidString)/Containers/\(containerID.uuidString)", isDirectory: true)
        try fm.createDirectory(at: versionDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: containerDir, withIntermediateDirectories: true)

        try Data("BINARY-V21".utf8).write(to: versionDir.appendingPathComponent("Guest.app"))
        let saveData = Data("CONTAINER-USER-SAVE".utf8)
        try saveData.write(to: containerDir.appendingPathComponent("save.dat"))

        let vOld = await manager.registerVersion(
            GuestInstalledVersion(
                appID: knownAppID,
                marketingVersion: "2.1",
                buildNumber: "88",
                binaryRelativePath: versionRelPath,
                sha256Digest: "aaa",
                isActiveVersion: false
            )
        )
        _ = await manager.registerVersion(
            GuestInstalledVersion(
                appID: knownAppID,
                marketingVersion: "2.2",
                buildNumber: "90",
                binaryRelativePath: "Guests/\(knownAppID.uuidString)/Versions/v22",
                sha256Digest: "bbb",
                isActiveVersion: true
            )
        )

        // deleteVersion deletes the version binary directory on disk while keeping container data intact
        let report = try await manager.deleteVersion(id: vOld.id)
        #expect(report.containerDataPreserved)
        #expect(!fm.fileExists(atPath: versionDir.path))
        #expect(try Data(contentsOf: containerDir.appendingPathComponent("save.dat")) == saveData)

        // Create system Bookmarks folder (must NOT be reported as orphaned) and a real orphaned app container
        let bookmarksDir = root.appendingPathComponent("Guests/Bookmarks", isDirectory: true)
        try fm.createDirectory(at: bookmarksDir, withIntermediateDirectories: true)
        try Data("bm".utf8).write(to: bookmarksDir.appendingPathComponent("abc.bookmark"))

        let orphanAppID = UUID().uuidString
        let orphanContainerID = UUID().uuidString
        let orphanDir = root.appendingPathComponent("Guests/\(orphanAppID)/Containers/\(orphanContainerID)", isDirectory: true)
        try fm.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        let diaryBytes = Data("Dear diary, please recover me.".utf8)
        let photoBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02, 0x03, 0x04])
        try diaryBytes.write(to: orphanDir.appendingPathComponent("diary.txt"))
        try photoBytes.write(to: orphanDir.appendingPathComponent("photo.png"))

        // scanUnlinkedDataCandidates discovers ONLY the orphaned container with real byte size and file count
        let candidates = try await manager.scanUnlinkedDataCandidates(knownAppIDs: [knownAppID.uuidString])
        #expect(candidates.count == 1)
        let candidate = try #require(candidates.first)
        #expect(candidate.folderRelativePath == "Guests/\(orphanAppID)/Containers/\(orphanContainerID)")
        #expect(candidate.sizeBytes == Int64(diaryBytes.count + photoBytes.count))
        #expect(candidate.evidenceDescription.contains("2 files"))

        // stageUnlinkedRecovery copies real files safely to staging while keeping original untouched
        let stagedOutcome = try await manager.stageUnlinkedRecovery(
            candidateID: candidate.id,
            destinationRelativePath: "Guests/Recovered/Target",
            destinationExists: false,
            providerOnline: true
        )
        guard case .stagedForRecovery(_, let stagedPath, let preservedOriginal) = stagedOutcome else {
            Issue.record("Expected stagedForRecovery outcome.")
            return
        }
        #expect(preservedOriginal)
        let stagedDir = root.appendingPathComponent(stagedPath, isDirectory: true)
        #expect(try Data(contentsOf: stagedDir.appendingPathComponent("diary.txt")) == diaryBytes)
        #expect(try Data(contentsOf: stagedDir.appendingPathComponent("photo.png")) == photoBytes)
        #expect(try Data(contentsOf: orphanDir.appendingPathComponent("diary.txt")) == diaryBytes)

        // Existing destination on disk triggers conflict protection even if destinationExists flag is false
        let existingDest = root.appendingPathComponent("Guests/ExistingDest", isDirectory: true)
        try fm.createDirectory(at: existingDest, withIntermediateDirectories: true)
        let conflictOutcome = try await manager.stageUnlinkedRecovery(
            candidateID: candidate.id,
            destinationRelativePath: "Guests/ExistingDest",
            destinationExists: false,
            providerOnline: true
        )
        guard case .preservedBothCopiesOnConflict = conflictOutcome else {
            Issue.record("Expected on-disk destination conflict to preserve both copies.")
            return
        }
    }
}
