import Foundation
import Testing
import VelaCore
@testable import VelaGuests

@Suite("LiveContainer · Guest Versions, Unlinked Data Recovery, Opt-in Cache Cleanup, and Hidden Privacy Guard")
struct VersionsCleanupAndPrivacyTests {
    @Test("Version deletion preserves data, downgrade creates reversible checkpoint, Unlinked Data preserves copies, and opt-in cache cleanup reports '2 cleaned, 1 unavailable'")
    func versionsCheckpointsUnlinkedDataAndPartialCacheCleanup() async throws {
        let appID = UUID()
        let containerID = UUID()
        let versionManager = GuestVersionManager()

        let vOld = await versionManager.registerVersion(
            GuestInstalledVersion(appID: appID, marketingVersion: "2.1", buildNumber: "88", binaryRelativePath: "v21", sha256Digest: "aaa", isActiveVersion: false)
        )
        let vNew = await versionManager.registerVersion(
            GuestInstalledVersion(appID: appID, marketingVersion: "2.2", buildNumber: "90", binaryRelativePath: "v22", sha256Digest: "bbb", isActiveVersion: true)
        )

        // Prepare downgrade creates reversible checkpoint before switching
        let prep = try await versionManager.prepareDowngrade(appID: appID, containerID: containerID, toVersionID: vOld.id, currentDataBytes: 5_000_000)
        #expect(prep.isReversible)
        #expect(prep.checkpoint.sourceVersionDisplay == "2.2 (90)")
        #expect(prep.checkpoint.targetVersionDisplay == "2.1 (88)")

        _ = try await versionManager.activateVersion(id: vOld.id, for: appID)
        #expect(await versionManager.activeVersion(for: appID)?.id == vOld.id)

        let rolledBack = try await versionManager.rollbackDowngrade(using: prep, appID: appID)
        #expect(rolledBack.restoredVersion.id == vNew.id)

        // Deleting an app version NEVER deletes container data
        let deleteReport = try await versionManager.deleteVersion(id: vOld.id)
        #expect(deleteReport.containerDataPreserved)
        #expect(deleteReport.remainingVersionCount == 1)

        // Recover Unlinked Data stages safely, preserves both copies on conflict, and defers offline provider
        let localCandidate = UnlinkedDataCandidate(
            folderRelativePath: "Orphans/FolderA",
            folderDisplayName: "FolderA",
            sizeBytes: 12_000,
            lastModifiedAt: Date(),
            candidateAppBundleID: "com.example.atlas",
            candidateAppName: "Atlas",
            evidenceDescription: "Matched container metadata plist",
            isExternalProvider: false
        )
        let externalCandidate = UnlinkedDataCandidate(
            folderRelativePath: "Orphans/CloudFolder",
            folderDisplayName: "CloudFolder",
            sizeBytes: 42_000,
            lastModifiedAt: Date(),
            evidenceDescription: "External provider folder",
            isExternalProvider: true
        )
        await versionManager.registerUnlinkedCandidates([localCandidate, externalCandidate])

        let staged = try await versionManager.stageUnlinkedRecovery(
            candidateID: localCandidate.id,
            destinationRelativePath: "Guests/Recovered/FolderA",
            destinationExists: false,
            providerOnline: true
        )
        guard case .stagedForRecovery(_, _, let preservedOriginal) = staged else {
            Issue.record("Expected safe recovery staging.")
            return
        }
        #expect(preservedOriginal)

        let conflict = try await versionManager.stageUnlinkedRecovery(
            candidateID: localCandidate.id,
            destinationRelativePath: "Guests/Recovered/FolderA",
            destinationExists: true,
            providerOnline: true
        )
        guard case .preservedBothCopiesOnConflict = conflict else {
            Issue.record("Conflict must preserve both copies with no automatic deletion.")
            return
        }

        let offline = try await versionManager.stageUnlinkedRecovery(
            candidateID: externalCandidate.id,
            destinationRelativePath: "Guests/Recovered/CloudFolder",
            destinationExists: false,
            providerOnline: false
        )
        guard case .deferredProviderOffline = offline else {
            Issue.record("Offline provider must defer safely without deleting.")
            return
        }

        // Opt-in CacheCleanupPlanner: auto-clean defaults false; partial outcome "2 cleaned, 1 unavailable"
        let cleaner = CacheCleanupPlanner()
        #expect(await cleaner.isAutoCleanOptInEnabled == false)

        let items = [
            CacheCleanupItem(id: UUID(), containerName: "Personal", recoverableBytes: 10_000, isActiveSession: false, isExternalFolderAccessible: true),
            CacheCleanupItem(id: UUID(), containerName: "Work", recoverableBytes: 25_000, isActiveSession: false, isExternalFolderAccessible: true),
            CacheCleanupItem(id: UUID(), containerName: "Revoked Drive", recoverableBytes: 90_000, isActiveSession: false, isExternalFolderAccessible: false),
        ]
        let preview = await cleaner.previewCleanup(items: items)
        #expect(preview.totalRecoverableBytes == 35_000)
        #expect(preview.unavailableExternalFolders.count == 1)

        let report = await cleaner.executeCleanup(items: items, clearCache: { _ in true })
        #expect(report.cleanedCount == 2)
        #expect(report.unavailableCount == 1)
        #expect(report.summaryText == "2 cleaned, 1 unavailable")
        #expect(report.preservedDocumentsAndSignIns)
        #expect(report.preservedVersionCheckpoints)
    }

    @Test("HiddenAppPrivacyGuard filters hidden apps across all 7 surfaces and drops pending URL when auth is cancelled")
    func hiddenAppPrivacyGuardAcrossSurfacesAndCancelledAuth() async throws {
        let guardActor = HiddenAppPrivacyGuard()
        let visibleApp = AppRecord(
            bundleIdentifier: "com.example.public",
            displayName: "Notes",
            copyKind: .guestInVela,
            version: AppVersionDescriptor(marketingVersion: "1.0"),
            origin: AppOriginProvenance(kind: .filesImport),
            isHidden: false,
            iconRelativePath: "icons/notes.png"
        )
        let hiddenApp = AppRecord(
            bundleIdentifier: "com.example.vault",
            displayName: "Private Vault",
            copyKind: .guestInVela,
            version: AppVersionDescriptor(marketingVersion: "1.0"),
            origin: AppOriginProvenance(kind: .filesImport),
            isHidden: true,
            iconRelativePath: "icons/vault.png"
        )

        let hiddenContainer = GuestContainer(
            appID: hiddenApp.id,
            name: "Personal",
            storageLocation: .onThisDevice(relativePath: "Guests/hidden"),
            isHiddenApp: true
        )
        let visibleContainer = GuestContainer(
            appID: visibleApp.id,
            name: "Personal",
            storageLocation: .onThisDevice(relativePath: "Guests/visible"),
            isHiddenApp: false
        )

        // When unauthenticated, ALL 7 surfaces exclude hidden apps, containers, titles, icons, and text references
        for surface in PrivacySurface.allCases {
            let filteredApps = await guardActor.filterApps([visibleApp, hiddenApp], for: surface)
            #expect(filteredApps.map(\.id) == [visibleApp.id])

            let filteredContainers = await guardActor.filterContainers([visibleContainer, hiddenContainer], for: surface)
            #expect(filteredContainers.map(\.id) == [visibleContainer.id])

            let presentation = await guardActor.presentationMetadata(for: hiddenApp, on: surface)
            #expect(presentation.isRedacted)
            #expect(presentation.title == nil)
            #expect(presentation.iconRelativePath == nil)
        }

        let scrubbedDiag = await guardActor.scrubHiddenReferences(
            in: "Crash while opening Private Vault (com.example.vault) icon icons/vault.png",
            hiddenApps: [hiddenApp],
            for: .diagnostics
        )
        #expect(!scrubbedDiag.contains("Private Vault"))
        #expect(!scrubbedDiag.contains("com.example.vault"))
        #expect(!scrubbedDiag.contains("icons/vault.png"))

        // Stage locked route with pending URL -> cancel authentication -> pending URL is dropped cleanly!
        let pendingURL = try #require(URL(string: "vela://app/\(hiddenApp.id.uuidString)"))
        _ = await guardActor.stageLockedRoute(appID: hiddenApp.id, containerID: hiddenContainer.id, pendingURL: pendingURL)

        let cancelledDecision = await guardActor.completeAuthentication(succeeded: false)
        guard case .cancelledDroppedPendingRoute(let droppedAppID, let droppedURL) = cancelledDecision else {
            Issue.record("Cancelling authentication must drop pending hidden launch and URL.")
            return
        }
        #expect(droppedAppID == hiddenApp.id)
        #expect(droppedURL == pendingURL)
        #expect(await guardActor.pendingRoute == nil)
        #expect(await guardActor.isAuthenticated == false)

        // Even after interactive auth succeeds, system-external surfaces stay filtered!
        _ = await guardActor.stageLockedRoute(appID: hiddenApp.id, containerID: hiddenContainer.id, pendingURL: pendingURL)
        let okDecision = await guardActor.completeAuthentication(succeeded: true)
        guard case .authorized(let route) = okDecision else {
            Issue.record("Expected authorized route when authentication succeeds.")
            return
        }
        #expect(route.pendingURL == pendingURL)
        #expect(await guardActor.filterApps([visibleApp, hiddenApp], for: .search).count == 2)
        for externalSurface in [PrivacySurface.spotlight, .shortcuts, .notifications, .diagnostics, .aiContext] {
            #expect(await guardActor.filterApps([visibleApp, hiddenApp], for: externalSurface).map(\.id) == [visibleApp.id])
        }
    }

    @Test("GuestVersionManager persists versions and checkpoints and copies real container files during prepareDowngrade")
    func versionPersistenceAndCheckpointDirectoryCopy() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-versions-\(UUID().uuidString)")
        let sourceDir = root.appendingPathComponent("LiveContainerData")
        let checkpointDir = root.appendingPathComponent("CheckpointCopy")
        try fm.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let payload = Data("user-save-data-v2.2".utf8)
        try payload.write(to: sourceDir.appendingPathComponent("save.dat"))

        let fileStore = AtomicFileStore(rootDirectory: root.appendingPathComponent("Store"))
        let manager = GuestVersionManager(fileStore: fileStore)
        let appID = UUID()
        let containerID = UUID()

        let vOld = await manager.registerVersion(
            GuestInstalledVersion(appID: appID, marketingVersion: "2.1", buildNumber: "88", binaryRelativePath: "v21", sha256Digest: "aaa", isActiveVersion: false)
        )
        _ = await manager.registerVersion(
            GuestInstalledVersion(appID: appID, marketingVersion: "2.2", buildNumber: "90", binaryRelativePath: "v22", sha256Digest: "bbb", isActiveVersion: true)
        )

        let prep = try await manager.prepareDowngrade(
            appID: appID,
            containerID: containerID,
            toVersionID: vOld.id,
            currentDataBytes: 0,
            sourceContainerDirectory: sourceDir,
            checkpointDirectory: checkpointDir
        )
        #expect(prep.checkpoint.byteCount == Int64(payload.count))
        #expect(try Data(contentsOf: checkpointDir.appendingPathComponent("save.dat")) == payload)

        let reloaded = GuestVersionManager(fileStore: fileStore)
        await reloaded.loadPersisted()
        #expect(await reloaded.versions(for: appID).count == 2)
        #expect(await reloaded.checkpoint(id: prep.checkpoint.id)?.byteCount == Int64(payload.count))
    }
}
