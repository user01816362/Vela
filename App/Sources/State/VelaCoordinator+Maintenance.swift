import AppIntents
import CoreSpotlight
import Foundation
import VelaCore
import VelaGuests
import VelaSigning

/// Maintenance, notification scheduling, orphan-data recovery, local file cleanup,
/// and hidden-app privacy synchronization helpers for `VelaAppCoordinator`.
public extension VelaAppCoordinator {
    /// Builds expiry-refreshable candidates for all visible managed on-device apps.
    func refreshableAppItems() -> [RefreshableAppItem] {
        library.records
            .filter { $0.copyKind == .installedOnDevice && !$0.isHidden }
            .map { record in
                RefreshCandidate(
                    appRecord: record,
                    certificateExpiry: record.isHostApp ? hostEntitlementAudit?.certificateExpiry : nil,
                    profileExpiry: record.effectiveExpiryDate,
                    isManagedByVela: true,
                    runningState: .notRunning,
                    hasVerifiedSelfRefreshRoute: false
                )
            }
    }

    /// Reconciles pending grouped expiry reminder notifications against current visible managed apps.
    @discardableResult
    func syncExpiryReminderNotifications(
        service: ExpiryReminderNotificationService = ExpiryReminderNotificationService(),
        enabled: Bool? = nil,
        leadHours: Int? = nil
    ) async -> ExpiryReminderSyncResult {
        let isEnabled = enabled ?? UserDefaults.standard.bool(
            forKey: ExpiryReminderNotificationService.remindersEnabledDefaultsKey
        )
        let resolvedLeadHours = leadHours ?? ExpiryReminderNotificationService.savedLeadHours()

        let notificationSafeApps = await hiddenPrivacy.filterApps(library.records, for: .notifications)
        let items: [RefreshableAppItem] = notificationSafeApps
            .filter { $0.copyKind == .installedOnDevice }
            .map { record in
                RefreshCandidate(
                    appRecord: record,
                    certificateExpiry: record.isHostApp ? hostEntitlementAudit?.certificateExpiry : nil,
                    profileExpiry: record.effectiveExpiryDate,
                    isManagedByVela: true,
                    runningState: .notRunning,
                    hasVerifiedSelfRefreshRoute: false
                )
            }

        return await service.syncExpiryReminders(
            enabled: isEnabled,
            leadHours: resolvedLeadHours,
            items: items,
            scheduler: refreshScheduler
        )
    }

    /// Scans `Guests/` on disk for real orphaned guest data folders and refreshes `unlinkedDataCandidates`.
    /// Passes all known app IDs (including hidden apps) so hidden containers are never flagged as orphans.
    func refreshUnlinkedDataCandidates() async {
        let knownAppIDs = Set(library.records.map(\.id))
        let discovered = (try? await guestVersions.scanUnlinkedDataCandidates(knownAppIDs: knownAppIDs)) ?? []
        unlinkedDataCandidates = discovered
    }

    /// Returns `true` when `appID` has at least one local archive or icon file present on disk.
    func hasStoredLocalFiles(for appID: UUID) async -> Bool {
        guard let record = library.record(id: appID) else { return false }
        let paths = candidateStoredFilePaths(for: record)
        for path in paths {
            if await fileStore.exists(at: path) {
                return true
            }
        }
        return false
    }

    /// Deletes locally stored archive and icon files for `appID` safely via `SafePath`,
    /// preserves files still referenced by another app record, updates `LibraryStore`,
    /// and refreshes the storage health snapshot. Returns total bytes reclaimed.
    @discardableResult
    func deleteStoredFiles(for appID: UUID) async throws -> Int64 {
        guard var record = library.record(id: appID) else { return 0 }

        let otherRecords = library.records.filter { $0.id != appID }
        let sharedPaths = Set(otherRecords.flatMap { candidateStoredFilePaths(for: $0) })
        let removablePaths = candidateStoredFilePaths(for: record).filter { !sharedPaths.contains($0) }

        var reclaimedBytes: Int64 = 0
        let fm = FileManager.default

        for relativePath in removablePaths {
            let safePath = try SafePath.resolve(relativePath: relativePath, inside: fileStore.rootDirectory)
            guard fm.fileExists(atPath: safePath.resolvedURL.path) else { continue }

            let fileSize = ((try? fm.attributesOfItem(atPath: safePath.resolvedURL.path)[.size]) as? NSNumber)?.int64Value ?? 0
            let report = await fileStore.removeDisposableFile(
                at: safePath.relativePath,
                preservedPreviousGoodFile: true
            )
            switch report.outcome {
            case .removed:
                reclaimedBytes += max(0, fileSize)
            case .alreadyMissing:
                continue
            case .failed(let reason):
                throw VelaError.archiveUnsafe(
                    stage: "storage_delete_files",
                    summary: reason,
                    code: "STORAGE_DELETE_FILES_FAILED"
                )
            }
        }

        if record.copyKind == .savedFile || record.copyKind == .signedOutput {
            library.removeRecord(id: appID)
            router.libraryPath.removeAll { $0 == .library(appID: appID) }
            if router.selectedSplitSubject == .library(appID: appID) {
                router.selectedSplitSubject = nil
            }
        } else {
            record.archiveRelativePath = nil
            record.iconRelativePath = nil
            record.version.sizeBytes = nil
            if record.copyKind != .installedOnDevice && record.copyKind != .guestInVela {
                record.copyKind = .inactiveBackup
            }
            library.upsert(record)
        }

        systemHealthSnapshot = await healthGuard.captureSnapshot(for: fileStore.rootDirectory)
        await refreshUnlinkedDataCandidates()
        refreshLibraryBanner()
        return reclaimedBytes
    }

    /// Toggles `AppRecord.isHidden` while keeping `HiddenAppPrivacyGuard`, `VelaIntentStore`,
    /// Spotlight AppEntity indexing, and pending expiry reminders strictly synchronized.
    func toggleHiddenState(for appID: UUID) async {
        guard var record = library.record(id: appID) else { return }
        record.isHidden.toggle()
        library.upsert(record)

        let spotlightIndex = CSSearchableIndex.default()
        if record.isHidden {
            if let pending = await hiddenPrivacy.pendingRoute, pending.appID == appID {
                await hiddenPrivacy.lock()
            }
            try? await spotlightIndex.deleteAppEntities(
                identifiedBy: [record.id],
                ofType: VelaAppEntity.self
            )
        } else {
            try? await spotlightIndex.indexAppEntities([VelaAppEntity(record: record)])
        }

        _ = await syncExpiryReminderNotifications()
        refreshLibraryBanner()
    }

    /// Synchronizes `CapacityPlanner` with observed on-device apps, explicitly counting
    /// Vela itself as an active host slot and honestly reporting unverified external capacity
    /// instead of displaying a stale `0 of 3 active` state.
    func syncObservedCapacityState() async {
        let hostBundleID = hostEntitlementAudit?.bundleIdentifier
            ?? Bundle.main.bundleIdentifier
            ?? "app.vela.ios"
        let hostTeamID = hostEntitlementAudit?.teamID
            ?? signingIdentities.first?.teamID
            ?? ""

        var occupants: [ActiveSlotOccupant] = library.records
            .filter { $0.copyKind == .installedOnDevice }
            .map { record in
                ActiveSlotOccupant(
                    bundleIdentifier: record.bundleIdentifier,
                    displayName: record.displayName,
                    isHostApp: record.isHostApp,
                    teamID: record.signingTeamID ?? hostTeamID,
                    signingFingerprint: record.signingCertificateFingerprint
                )
            }

        if !occupants.contains(where: \.isHostApp) {
            occupants.insert(
                ActiveSlotOccupant(
                    bundleIdentifier: hostBundleID,
                    displayName: "Vela",
                    isHostApp: true,
                    teamID: hostTeamID,
                    signingFingerprint: nil
                ),
                at: 0
            )
        }

        let usedAppIDs = Set(
            occupants.map(\.bundleIdentifier)
                + library.records.flatMap(\.embeddedExtensionBundleIDs)
        ).count
        let quota = AppIDQuotaState(usedCount: min(usedAppIDs, 10), maxCount: 10)
        await capacityPlanner.updateObservedState(
            activeOccupants: occupants,
            externalAppsState: .unverified,
            appIDQuota: quota
        )
        activity.capacitySummary = await capacityPlanner.currentSummary()
    }

    func queueRefreshBatchFromIntent(targetAppID: UUID?) async -> RefreshBatchResult {
        let visibleInstalled = library.records.filter { record in
            !record.isHidden && record.copyKind == .installedOnDevice
                && (targetAppID == nil || record.id == targetAppID)
        }
        let candidates = visibleInstalled.map { record in
            RefreshCandidate(
                appRecord: record,
                certificateExpiry: record.isHostApp ? hostEntitlementAudit?.certificateExpiry : nil,
                profileExpiry: record.effectiveExpiryDate,
                isManagedByVela: true,
                runningState: .notRunning,
                hasVerifiedSelfRefreshRoute: false
            )
        }
        let plan = refreshScheduler.buildPlan(candidates: candidates)
        let now = Date()
        let results = plan.orderedExecutionQueue.map { entry in
            RefreshItemResult(
                appID: entry.appID,
                bundleIdentifier: entry.bundleIdentifier,
                displayName: entry.displayName,
                isHostApp: entry.isHostApp,
                state: .queued,
                priorExpiryDate: entry.effectiveExpiryDate,
                observedExpiryDate: nil,
                attemptedAt: now
            )
        }
        let batch = refreshScheduler.buildBatchResult(
            results: results,
            attemptedAt: now,
            persistedReceiptBeforeHostClose: plan.orderedExecutionQueue.contains(where: \.isHostApp)
        )
        lastRefreshBatchResult = batch
        refreshLibraryBanner()
        return batch
    }

    func syncPersistedGuestContainersIntoLibrary() async {
        let all = await guestContainers.allContainers()
        let grouped = Dictionary(grouping: all, by: \.appID)
        library.containersByAppID = grouped
        for (appID, containers) in grouped {
            let active = await guestContainers.activeSelection(for: appID)
                ?? containers.first(where: \.isDefault)
                ?? containers.first
            if let active {
                library.activeContainerNameByAppID[appID] = active.name
            }
        }
    }

    func syncCatalogStateIntoStore() async {
        let restored = await VelaCatalogPersistenceHelper.restore(into: catalogEngine, from: fileStore)
        store.registeredSources = restored.sources
        store.sourceFolders = restored.folders
        store.feedsBySourceID = restored.feeds
    }

    private func candidateStoredFilePaths(for record: AppRecord) -> [String] {
        var paths: [String] = []
        if let archive = record.archiveRelativePath, !archive.isEmpty {
            paths.append(archive)
        } else if let digest = record.version.sha256Digest?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !digest.isEmpty {
            paths.append("Library/Archives/\(digest).ipa")
        }

        if let icon = record.iconRelativePath, !icon.isEmpty {
            paths.append(icon)
        } else if let digest = record.version.sha256Digest?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !digest.isEmpty {
            paths.append("Library/Icons/\(digest).png")
        }
        return paths
    }
}
