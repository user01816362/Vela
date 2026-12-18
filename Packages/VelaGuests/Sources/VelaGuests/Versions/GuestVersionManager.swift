import Foundation
import VelaCore

private struct PersistedGuestVersionSnapshot: Sendable, Codable {
    let versions: [GuestInstalledVersion]
    let checkpoints: [GuestDataCheckpoint]
}

/// Manages multiple installed versions per guest app, keeps version deletion strictly separate
/// from container data deletion, creates reversible pre-downgrade data checkpoints, and handles
/// safe `Recover Unlinked Data` staging without automatic deletion.
public actor GuestVersionManager {
    private var versionsByID: [UUID: GuestInstalledVersion] = [:]
    private var checkpointsByID: [UUID: GuestDataCheckpoint] = [:]
    private var unlinkedCandidatesByID: [UUID: UnlinkedDataCandidate] = [:]
    private var stagedRecoveriesByCandidateID: [UUID: String] = [:]
    private let fileStore: AtomicFileStore?
    private let persistencePath: String

    public init(
        fileStore: AtomicFileStore? = nil,
        persistencePath: String = "Guests/versions.json"
    ) {
        self.fileStore = fileStore
        self.persistencePath = persistencePath
    }

    public func loadPersisted() async {
        guard let fileStore else { return }
        if let loaded = try? await fileStore.load(
            PersistedGuestVersionSnapshot.self,
            from: persistencePath,
            quarantineIfCorrupt: false
        ), let snapshot = loaded.value {
            versionsByID = Dictionary(snapshot.versions.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            checkpointsByID = Dictionary(snapshot.checkpoints.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            return
        }
        if let legacy = try? await fileStore.load([GuestInstalledVersion].self, from: persistencePath),
           let items = legacy.value {
            versionsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        }
    }

    @discardableResult
    public func registerVersion(_ version: GuestInstalledVersion) async -> GuestInstalledVersion {
        var entry = version
        let existingForApp = versions(for: version.appID)
        if entry.isActiveVersion || existingForApp.isEmpty {
            for item in existingForApp {
                versionsByID[item.id]?.isActiveVersion = false
            }
            entry.isActiveVersion = true
        }
        versionsByID[entry.id] = entry
        await persist()
        return entry
    }

    public func versions(for appID: UUID) -> [GuestInstalledVersion] {
        versionsByID.values
            .filter { $0.appID == appID }
            .sorted { lhs, rhs in
                if lhs.isActiveVersion != rhs.isActiveVersion {
                    return lhs.isActiveVersion && !rhs.isActiveVersion
                }
                return lhs.installedAt > rhs.installedAt
            }
    }

    public func activeVersion(for appID: UUID) -> GuestInstalledVersion? {
        versions(for: appID).first(where: \.isActiveVersion)
    }

    public func version(id: UUID) -> GuestInstalledVersion? {
        versionsByID[id]
    }

    /// Deletes ONLY an installed app version binary record while leaving all container data untouched.
    public func deleteVersion(id versionID: UUID) async throws -> VersionDeletionReport {
        guard let removed = versionsByID.removeValue(forKey: versionID) else {
            throw VelaError.archiveUnsafe(
                stage: "guest_version_delete",
                summary: "Guest app version could not be found.",
                code: "GUEST_VERSION_NOT_FOUND"
            )
        }
        let remaining = versions(for: removed.appID)
        if removed.isActiveVersion, let fallback = remaining.first {
            versionsByID[fallback.id]?.isActiveVersion = true
        }
        await persist()
        return VersionDeletionReport(
            deletedVersionID: removed.id,
            versionDisplay: removed.displayVersion,
            containerDataPreserved: true,
            remainingVersionCount: remaining.count
        )
    }

    /// Creates a reversible data checkpoint before downgrading so an older executable
    /// that cannot read newer container data can always roll back safely.
    public func prepareDowngrade(
        appID: UUID,
        containerID: UUID,
        toVersionID targetVersionID: UUID,
        currentDataBytes: Int64,
        sourceContainerDirectory: URL? = nil,
        checkpointDirectory: URL? = nil,
        now: Date = Date()
    ) async throws -> DowngradePreparation {
        guard let currentActive = activeVersion(for: appID) else {
            throw VelaError.archiveUnsafe(
                stage: "guest_downgrade_prepare",
                summary: "No currently active guest version was found for downgrade.",
                code: "GUEST_NO_ACTIVE_VERSION"
            )
        }
        guard let target = versionsByID[targetVersionID], target.appID == appID else {
            throw VelaError.archiveUnsafe(
                stage: "guest_downgrade_prepare",
                summary: "Target guest version could not be found.",
                code: "GUEST_TARGET_VERSION_NOT_FOUND"
            )
        }

        let checkpointID = UUID()
        let checkpointRelativePath = "Guests/\(appID.uuidString)/Checkpoints/\(checkpointID.uuidString)"
        var resolvedBytes = currentDataBytes

        if let sourceDir = sourceContainerDirectory,
           FileManager.default.fileExists(atPath: sourceDir.path) {
            let destinationDir: URL
            if let explicitDir = checkpointDirectory {
                destinationDir = explicitDir
            } else if let rootDir = fileStore?.rootDirectory {
                destinationDir = try SafePath.resolve(relativePath: checkpointRelativePath, inside: rootDir).resolvedURL
            } else {
                throw VelaError.archiveUnsafe(
                    stage: "guest_downgrade_prepare",
                    summary: "No checkpoint destination directory is configured for copying container files.",
                    code: "GUEST_CHECKPOINT_DEST_MISSING"
                )
            }
            let copiedBytes = try copyContainerDirectory(from: sourceDir, to: destinationDir)
            if resolvedBytes <= 0 {
                resolvedBytes = copiedBytes
            }
        }

        let checkpoint = GuestDataCheckpoint(
            id: checkpointID,
            appID: appID,
            containerID: containerID,
            sourceVersionDisplay: currentActive.displayVersion,
            targetVersionDisplay: target.displayVersion,
            checkpointRelativePath: checkpointRelativePath,
            byteCount: resolvedBytes,
            createdAt: now
        )
        checkpointsByID[checkpointID] = checkpoint
        await persist()

        return DowngradePreparation(
            checkpoint: checkpoint,
            previousVersionID: currentActive.id,
            targetVersionID: target.id,
            isReversible: true
        )
    }

    /// Activates an installed version (e.g., after checkpointing a downgrade or rolling back).
    @discardableResult
    public func activateVersion(id versionID: UUID, for appID: UUID) async throws -> GuestInstalledVersion {
        guard let target = versionsByID[versionID], target.appID == appID else {
            throw VelaError.archiveUnsafe(
                stage: "guest_version_activate",
                summary: "Requested version is not installed for this guest app.",
                code: "GUEST_VERSION_NOT_FOUND"
            )
        }
        for item in versions(for: appID) {
            versionsByID[item.id]?.isActiveVersion = (item.id == versionID)
        }
        await persist()
        return versionsByID[versionID] ?? target
    }

    public func checkpoints(for containerID: UUID) -> [GuestDataCheckpoint] {
        checkpointsByID.values
            .filter { $0.containerID == containerID }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func checkpoint(id checkpointID: UUID) -> GuestDataCheckpoint? {
        checkpointsByID[checkpointID]
    }

    /// Rolls back a downgrade by verifying the checkpoint still exists and reactivating `previousVersionID`.
    public func rollbackDowngrade(
        using preparation: DowngradePreparation,
        appID: UUID
    ) async throws -> (restoredVersion: GuestInstalledVersion, checkpoint: GuestDataCheckpoint) {
        guard let checkpoint = checkpointsByID[preparation.checkpoint.id] else {
            throw VelaError.restoreIncompleteError(
                stage: "guest_downgrade_rollback",
                summary: "Pre-downgrade checkpoint is missing."
            )
        }
        let restored = try await activateVersion(id: preparation.previousVersionID, for: appID)
        return (restored, checkpoint)
    }

    // MARK: - Recover Unlinked Data

    public func registerUnlinkedCandidates(_ candidates: [UnlinkedDataCandidate]) {
        for candidate in candidates {
            unlinkedCandidatesByID[candidate.id] = candidate
        }
    }

    public func unlinkedCandidates() -> [UnlinkedDataCandidate] {
        unlinkedCandidatesByID.values.sorted { lhs, rhs in
            if lhs.lastModifiedAt != rhs.lastModifiedAt {
                return lhs.lastModifiedAt > rhs.lastModifiedAt
            }
            return lhs.folderDisplayName < rhs.folderDisplayName
        }
    }

    /// Safely stages an unlinked data folder for recovery without automatic deletion.
    /// If the destination already exists or the provider is offline, preserves both copies untouched.
    public func stageUnlinkedRecovery(
        candidateID: UUID,
        destinationRelativePath: String,
        destinationExists: Bool,
        providerOnline: Bool
    ) throws -> UnlinkedDataRecoveryOutcome {
        guard let candidate = unlinkedCandidatesByID[candidateID] else {
            throw VelaError.archiveUnsafe(
                stage: "unlinked_data_recover",
                summary: "Unlinked storage folder candidate was not found.",
                code: "UNLINKED_CANDIDATE_NOT_FOUND"
            )
        }
        _ = try SafePath.validatedRelativeComponents(from: destinationRelativePath)

        if candidate.isExternalProvider && !providerOnline {
            return .deferredProviderOffline(
                candidateID: candidate.id,
                reason: "The external storage provider is offline. Both copies remain untouched until it reconnects."
            )
        }

        if destinationExists {
            return .preservedBothCopiesOnConflict(
                candidateID: candidate.id,
                existingDestinationPath: destinationRelativePath,
                reason: "A folder already exists at the destination. Both copies were preserved with no automatic deletion."
            )
        }

        let stagedPath = "RecoveryStaging/\(candidate.id.uuidString)/\(SafePath.sanitizeDisplayFilename(candidate.folderDisplayName, fallback: "RecoveredData"))"
        stagedRecoveriesByCandidateID[candidate.id] = stagedPath
        return .stagedForRecovery(
            candidateID: candidate.id,
            stagedRelativePath: stagedPath,
            preservedOriginalCopy: true
        )
    }

    public func stagedRecoveryPath(for candidateID: UUID) -> String? {
        stagedRecoveriesByCandidateID[candidateID]
    }

    private func copyContainerDirectory(from sourceURL: URL, to destinationURL: URL) throws -> Int64 {
        let fm = FileManager.default
        let canonicalSource = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalDest = destinationURL.standardizedFileURL.resolvingSymlinksInPath()
        guard canonicalSource.path != canonicalDest.path,
              !canonicalDest.path.hasPrefix(canonicalSource.path + "/") else {
            throw VelaError.archiveUnsafe(
                stage: "guest_downgrade_prepare",
                summary: "Checkpoint destination cannot be inside the source container directory.",
                code: "GUEST_CHECKPOINT_PATH_CONFLICT"
            )
        }

        let parent = canonicalDest.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let tempURL = parent.appendingPathComponent(".\(canonicalDest.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try fm.copyItem(at: canonicalSource, to: tempURL)
            if fm.fileExists(atPath: canonicalDest.path) {
                _ = try fm.replaceItemAt(canonicalDest, withItemAt: tempURL, backupItemName: nil, options: .usingNewMetadataOnly)
            } else {
                try fm.moveItem(at: tempURL, to: canonicalDest)
            }
        } catch {
            _ = AtomicFileStore.removeDisposableFile(at: tempURL, preservedPreviousGoodFile: true)
            throw error
        }

        guard let enumerator = fm.enumerator(at: canonicalDest, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true, let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private func persist() async {
        guard let fileStore else { return }
        let snapshot = PersistedGuestVersionSnapshot(
            versions: Array(versionsByID.values),
            checkpoints: Array(checkpointsByID.values)
        )
        try? await fileStore.save(snapshot, to: persistencePath)
    }
}

private extension VelaError {
    static func restoreIncompleteError(stage: String, summary: String) -> VelaError {
        VelaError(
            category: .restoreIncomplete,
            stage: stage,
            userSummary: summary,
            correctiveAction: "Inspect saved checkpoints and restore from a verified backup.",
            technicalCode: "GUEST_CHECKPOINT_MISSING",
            isRetryable: false
        )
    }
}
