import Foundation
import VelaCore
import VelaStore

public extension VelaAppCoordinator {
    /// Lazily initializes and returns the live streaming HTTPS downloader backed by `transferQueue`.
    func resolvedLiveDownloader() -> LiveTransferDownloader {
        if let existing = store.liveDownloader { return existing }
        let created = LiveTransferDownloader(transferQueue: transferQueue)
        store.liveDownloader = created
        return created
    }

    /// Executes a region-scoped Apple App Store catalog search protected by `StoreAccountManager`
    /// generation tokens so stale responses from earlier queries or regions are discarded cleanly.
    func performCatalogSearch(query: String) async {
        store.catalogSearchTask?.cancel()
        store.catalogSearchTask = nil

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            _ = await storeAccounts.beginSearch(query: "")
            store.catalogResults = []
            store.isSearchingCatalog = false
            store.catalogSearchError = nil
            return
        }

        let regionCode = store.browsingRegionCode
        await storeAccounts.setBrowsingRegion(regionCode)
        let generation = await storeAccounts.beginSearch(query: trimmed)
        let accountID = await storeAccounts.contextBinding().activePurchasingAccountID
        store.isSearchingCatalog = true
        store.catalogSearchError = nil

        let searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let items = try await self.store.catalogClient.search(query: trimmed, regionCode: regionCode)
                guard !Task.isCancelled else { return }
                let response = StoreSearchResponse(
                    requestGeneration: generation, browsingRegionCode: regionCode,
                    accountID: accountID, query: trimmed, items: items.map { $0.asSearchResultItem() }
                )
                let accepted = await self.storeAccounts.applySearchResponse(response)
                guard accepted, !Task.isCancelled, self.store.browsingRegionCode == regionCode else { return }
                self.store.catalogResults = items
                self.store.catalogSearchError = nil
                self.store.isSearchingCatalog = false
            } catch is CancellationError {
                if self.store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.store.isSearchingCatalog = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                let currentGen = await self.storeAccounts.currentSearchState().currentGeneration
                guard currentGen == generation else { return }
                self.store.catalogResults = []
                self.store.catalogSearchError = (error as? VelaError)?.userSummary ?? error.localizedDescription
                self.store.isSearchingCatalog = false
            }
        }
        store.catalogSearchTask = searchTask
        await searchTask.value
    }

    /// Evaluates tracked Library apps against loaded AltSource feeds, updating Library & Store `Updates`.
    func recomputeSourceUpdates() async {
        let summary = await SourceUpdateChecker().checkForUpdates(
            installedApps: library.records, feeds: store.feeds, decisionStore: versionDecisions
        )
        store.updateCandidates = summary.availableUpdates
        library.updateAvailableAppIDs = summary.updateAvailableAppIDs
        store.updateAvailableScopes(hasUpdates: !summary.availableUpdates.isEmpty || !library.updateAvailableAppIDs.isEmpty)
        store.pendingDomainChange = summary.domainReviewRequired.compactMap(\.originChangeSummary).first { comp in
            !store.isOriginTrusted(bundleID: comp.bundleIdentifier, domain: comp.newDomain)
        }
        refreshLibraryBanner()
    }

    /// Enqueues and starts a live streaming HTTPS download with real-time progress and SHA-256 verification.
    @discardableResult
    func startLiveDownload(
        appName: String,
        bundleID: String,
        remoteURL: URL,
        expectedSHA256: String? = nil,
        sourceName: String? = nil,
        sourceID: String? = nil,
        version: String? = nil,
        expectedTotalBytes: Int64? = nil,
        appID: UUID? = nil,
        outcome: IntendedOutcome = .installOnDevice
    ) async -> UUID? {
        let trimmedDigest = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let finalDigest = (trimmedDigest?.isEmpty == true) ? nil : trimmedDigest
        let trimmedName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = trimmedName.isEmpty ? (sourceName ?? "Remote Package") : trimmedName
        let filename = SafePath.sanitizeDisplayFilename(version.map { "\(cleanName)-\($0).ipa" } ?? "\(cleanName).ipa", fallback: "Package.ipa")

        do {
            let transfer = try await transferQueue.enqueueTransfer(
                bundleIdentifier: bundleID, appName: cleanName, outcome: outcome, sourceURL: remoteURL,
                suggestedFilename: filename, expectedTotalBytes: expectedTotalBytes,
                expectedSHA256: finalDigest, accountID: store.activePurchasingAccountID, sourceID: sourceID
            )
            if let accountID = store.activePurchasingAccountID {
                await storeAccounts.bindTransfer(transfer.id, toAccountID: accountID)
            }
            var initialJob = transfer.job.transitioning(to: .downloading)
            initialJob.appID = appID
            activity.upsertJob(initialJob)
            activity.transfers = await transferQueue.allTransfers()
            store.activeTransferIDByJobID[initialJob.id] = transfer.id
            store.pausedJobIDs.remove(initialJob.id)
            refreshLibraryBanner()

            let downloader = resolvedLiveDownloader()
            launchManagedDownloadTask(jobID: initialJob.id, transferID: transfer.id, appID: appID) { onProgress in
                try await downloader.startDownload(
                    transferID: transfer.id, remoteURL: remoteURL,
                    expectedSHA256: finalDigest, approvedHosts: nil, onProgress: onProgress
                )
            }
            return initialJob.id
        } catch {
            activity.lastError = (error as? VelaError) ?? VelaError(
                category: .networkBlocked, stage: "transfer_download",
                userSummary: "Vela could not start this download.",
                correctiveAction: "Verify the HTTPS URL and network connection, then try again.",
                technicalCode: error.localizedDescription, isRetryable: true
            )
            return nil
        }
    }

    /// Pauses an active live download and persists server resume data when available.
    func pauseDownload(jobID: UUID) async {
        let transferID = store.activeTransferIDByJobID[jobID] ?? jobID
        let existingAppID = activity.job(id: jobID)?.appID
        store.pausedJobIDs.insert(jobID)

        let pausedRecord = await resolvedLiveDownloader().pauseDownload(transferID: transferID)
        store.activeDownloadTasks.removeValue(forKey: jobID)?.cancel()

        if let pausedRecord {
            var updatedJob = pausedRecord.job
            updatedJob.appID = existingAppID ?? updatedJob.appID
            activity.upsertJob(updatedJob)
        } else if let current = activity.job(id: jobID), !current.stage.isTerminal {
            activity.upsertJob(current.transitioning(to: .queued, waitReason: .waitingForNetwork))
        }
        activity.transfers = await transferQueue.allTransfers()
        refreshLibraryBanner()
    }

    /// Resumes a paused or interrupted transfer using persisted `resume.dat`, or restarts cleanly.
    func resumeDownload(jobID: UUID) async {
        let transferID = store.activeTransferIDByJobID[jobID] ?? jobID
        let existingAppID = activity.job(id: jobID)?.appID
        store.pausedJobIDs.remove(jobID)
        store.activeTransferIDByJobID[jobID] = transferID
        if let current = activity.job(id: jobID) {
            activity.upsertJob(current.transitioning(to: .downloading, waitReason: .none))
        }
        refreshLibraryBanner()

        let downloader = resolvedLiveDownloader()
        launchManagedDownloadTask(jobID: jobID, transferID: transferID, appID: existingAppID) { onProgress in
            try await downloader.resumeDownload(
                transferID: transferID, networkPath: .wifi, policy: .allowCellular,
                approvedHosts: nil, onProgress: onProgress
            )
        }
    }

    /// Cancels a live download, removes staging files, and releases any capacity reservations.
    func cancelDownload(jobID: UUID) async {
        if let existing = activity.job(id: jobID), !(existing.isCancellable && existing.stage.allowsCancellation) { return }
        let transferID = store.activeTransferIDByJobID[jobID] ?? jobID
        store.activeDownloadTasks.removeValue(forKey: jobID)?.cancel()
        store.clearTransferTracking(for: [jobID])
        await resolvedLiveDownloader().cancelDownload(transferID: transferID)

        if let current = activity.job(id: jobID) { activity.upsertJob(current.transitioning(to: .cancelled)) }
        _ = await capacityPlanner.releaseReservation(for: jobID)
        activity.capacitySummary = await capacityPlanner.currentSummary()
        await storeAccounts.releaseTransferBinding(transferID)
        activity.transfers = await transferQueue.allTransfers()
        refreshLibraryBanner()
    }

    /// Hands a completed downloaded IPA off to `importLocalIPA` and opens `ImportReviewSheet`.
    func reviewDownloadedPackage(jobID: UUID) async {
        var resolvedURL = store.downloadedFileURLByJobID[jobID]
        if resolvedURL == nil {
            let transferID = store.activeTransferIDByJobID[jobID] ?? jobID
            if let artifactID = await transferQueue.transfer(id: transferID)?.committedArtifactID,
               let url = try? await transferQueue.committedArtifactFileURL(id: artifactID) {
                store.downloadedFileURLByJobID[jobID] = url
                resolvedURL = url
            }
        }
        guard let fileURL = resolvedURL, FileManager.default.fileExists(atPath: fileURL.path) else {
            activity.lastError = VelaError.archiveUnsafe(
                stage: "transfer_review",
                summary: "The downloaded IPA file is no longer available on disk.",
                code: "DOWNLOADED_ARTIFACT_MISSING"
            )
            return
        }
        await importLocalIPA(from: fileURL)
    }

    /// Persists the user's trust decision for a pending source origin/domain change.
    func resolveDomainChange(trustNewOrigin: Bool) async {
        guard let comparison = store.pendingDomainChange else { return }
        if trustNewOrigin {
            guard comparison.digestStatus.allowsInstallation else { return }
            store.markOriginTrusted(bundleID: comparison.bundleIdentifier, domain: comparison.newDomain)
            let matchingFeed = store.feeds.first { feed in
                feed.domain.caseInsensitiveCompare(comparison.newDomain) == .orderedSame
                    || feed.apps.contains {
                        $0.bundleIdentifier == comparison.bundleIdentifier
                            && $0.sourceDomain.caseInsensitiveCompare(comparison.newDomain) == .orderedSame
                    }
            }
            for var record in library.records where record.bundleIdentifier == comparison.bundleIdentifier {
                record.origin.sourceDomain = comparison.newDomain
                record.origin.publisherName = comparison.newPublisherName
                if let matchingFeed { record.origin.sourceID = matchingFeed.id }
                if record.origin.kind == .filesImport { record.origin.kind = .altSource }
                library.upsert(record)
            }
        } else if let candidate = store.updateCandidates.first(where: {
            $0.bundleIdentifier == comparison.bundleIdentifier
                && $0.sourceDomain.caseInsensitiveCompare(comparison.newDomain) == .orderedSame
        }) {
            let key = VersionBuildIdentifier(marketingVersion: candidate.availableVersion, buildNumber: candidate.availableBuild)
            await versionDecisions.pauseThrough(
                bundleID: candidate.bundleIdentifier, sourceID: candidate.sourceID,
                channel: candidate.releaseChannel, versionKey: key
            )
        }
        store.pendingDomainChange = nil
        await recomputeSourceUpdates()
    }

    /// Hydrates persisted transfer journal records into live `ActivityQueueState` jobs on launch.
    func hydrateRestoredTransfers() async {
        _ = try? await transferQueue.restoreJournal()
        let restored = await transferQueue.allTransfers()
        activity.transfers = restored
        for record in restored {
            store.activeTransferIDByJobID[record.job.id] = record.id
            if record.job.stage == .completed, let artifactID = record.committedArtifactID,
               let url = try? await transferQueue.committedArtifactFileURL(id: artifactID),
               FileManager.default.fileExists(atPath: url.path) {
                store.downloadedFileURLByJobID[record.job.id] = url
            }
            if activity.job(id: record.job.id) != nil { continue }
            if !record.job.stage.isTerminal {
                store.pausedJobIDs.insert(record.job.id)
                activity.upsertJob(record.job.transitioning(to: .queued, waitReason: .waitingForNetwork, progress: record.job.progress))
            } else {
                activity.upsertJob(record.job)
            }
        }
        refreshLibraryBanner()
    }

    /// Removes terminal jobs from the Activity list without touching active or paused work.
    func clearFinishedActivityJobs() {
        let removedIDs = Set(activity.completedOrHistoricalJobs.map(\.id))
        guard !removedIDs.isEmpty else { return }
        activity.jobs.removeAll { removedIDs.contains($0.id) }
        store.clearTransferTracking(for: removedIDs)
        refreshLibraryBanner()
    }

    /// Persists both registered sources and local folder edits (`rename`, `delete`, `unassign`).
    func persistStoreCatalogState() async {
        let index = PersistedCatalogIndex(sources: store.registeredSources, folders: store.sourceFolders)
        try? await fileStore.save(index, to: VelaCatalogPersistenceHelper.indexPath)
    }

    private func launchManagedDownloadTask(
        jobID: UUID, transferID: UUID, appID: UUID?,
        operation: @escaping @Sendable (@escaping @Sendable (TransferRecord) -> Void) async throws -> TransferRecord
    ) {
        store.activeDownloadTasks[jobID]?.cancel()
        store.activeDownloadTasks[jobID] = Task { @MainActor [weak self] in
            guard let self else { return }
            let onProgress: @Sendable (TransferRecord) -> Void = { [weak self] updated in
                Task { @MainActor [weak self] in
                    guard let self, !self.store.pausedJobIDs.contains(jobID) else { return }
                    var progressed = updated.job
                    progressed.appID = appID ?? progressed.appID
                    self.activity.upsertJob(progressed)
                }
            }
            do {
                let completed = try await operation(onProgress)
                var finishedJob = completed.job
                finishedJob.appID = appID ?? finishedJob.appID
                if let artifactID = completed.committedArtifactID,
                   let committedURL = try? await self.transferQueue.committedArtifactFileURL(id: artifactID) {
                    self.store.downloadedFileURLByJobID[jobID] = committedURL
                }
                self.store.pausedJobIDs.remove(jobID)
                self.activity.upsertJob(finishedJob)
                await self.storeAccounts.releaseTransferBinding(transferID)
            } catch is CancellationError {
                // Pause and explicit cancel manage their own state transitions and bindings.
            } catch {
                let velaError = (error as? VelaError) ?? VelaError(
                    category: .networkBlocked, stage: "transfer_download",
                    userSummary: error.localizedDescription,
                    correctiveAction: "Check your connection and retry the download.",
                    technicalCode: "DOWNLOAD_FAILED", isRetryable: true
                )
                self.handleDownloadFailure(jobID: jobID, appID: appID, error: velaError)
                await self.storeAccounts.releaseTransferBinding(transferID)
            }
            self.store.activeDownloadTasks.removeValue(forKey: jobID)
            self.activity.transfers = await self.transferQueue.allTransfers()
            self.refreshLibraryBanner()
        }
    }

    private func handleDownloadFailure(jobID: UUID, appID: UUID?, error: VelaError) {
        guard !store.pausedJobIDs.contains(jobID),
              let existing = activity.job(id: jobID), existing.stage != .cancelled else { return }
        var failed = existing.transitioning(to: .failed, error: error)
        failed.appID = appID ?? failed.appID
        activity.upsertJob(failed)
        activity.lastError = error
    }
}
