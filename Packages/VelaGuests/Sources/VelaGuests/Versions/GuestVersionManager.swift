import Foundation
import VelaCore

private struct PersistedGuestVersionSnapshot: Sendable, Codable {
    let versions: [GuestInstalledVersion]
    let checkpoints: [GuestDataCheckpoint]
}

/// Manages multiple installed versions per guest app, keeps version deletion strictly separate
/// from container data deletion, creates reversible pre-downgrade data checkpoints, discovers
/// real orphaned guest data folders on disk, and safely stages non-destructive recovery copies.
public actor GuestVersionManager {
    private var versionsByID: [UUID: GuestInstalledVersion] = [:]
    private var checkpointsByID: [UUID: GuestDataCheckpoint] = [:]
    private var unlinkedCandidatesByID: [UUID: UnlinkedDataCandidate] = [:]
    private var stagedRecoveriesByCandidateID: [UUID: String] = [:]
    private let fileStore: AtomicFileStore?
    private let persistencePath: String

    public init(fileStore: AtomicFileStore? = nil, persistencePath: String = "Guests/versions.json") {
        self.fileStore = fileStore
        self.persistencePath = persistencePath
    }

    public func loadPersisted() async {
        guard let fileStore else { return }
        if let loaded = try? await fileStore.load(PersistedGuestVersionSnapshot.self, from: persistencePath, quarantineIfCorrupt: false),
           let snapshot = loaded.value {
            versionsByID = Dictionary(snapshot.versions.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            checkpointsByID = Dictionary(snapshot.checkpoints.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            return
        }
        if let legacy = try? await fileStore.load([GuestInstalledVersion].self, from: persistencePath), let items = legacy.value {
            versionsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        }
    }

    @discardableResult
    public func registerVersion(_ version: GuestInstalledVersion) async -> GuestInstalledVersion {
        var entry = version
        let existingForApp = versions(for: version.appID)
        if entry.isActiveVersion || existingForApp.isEmpty {
            for item in existingForApp { versionsByID[item.id]?.isActiveVersion = false }
            entry.isActiveVersion = true
        }
        versionsByID[entry.id] = entry
        await persist()
        return entry
    }

    public func versions(for appID: UUID) -> [GuestInstalledVersion] {
        versionsByID.values.filter { $0.appID == appID }.sorted { lhs, rhs in
            if lhs.isActiveVersion != rhs.isActiveVersion { return lhs.isActiveVersion && !rhs.isActiveVersion }
            return lhs.installedAt > rhs.installedAt
        }
    }

    public func activeVersion(for appID: UUID) -> GuestInstalledVersion? { versions(for: appID).first(where: \.isActiveVersion) }
    public func version(id: UUID) -> GuestInstalledVersion? { versionsByID[id] }

    /// Deletes an installed app version binary record and removes its SafePath-validated version
    /// archive/bundle directory on disk while leaving all container data completely untouched.
    public func deleteVersion(id versionID: UUID) async throws -> VersionDeletionReport {
        guard let target = versionsByID[versionID] else {
            throw archiveError("guest_version_delete", "Guest app version could not be found.", "GUEST_VERSION_NOT_FOUND")
        }

        let sharedByOther = versionsByID.values.contains { $0.id != versionID && $0.binaryRelativePath == target.binaryRelativePath }
        if let rootDir = fileStore?.rootDirectory, !sharedByOther {
            let safePath = try SafePath.resolve(relativePath: target.binaryRelativePath, inside: rootDir)
            guard !safePath.relativePath.split(separator: "/").contains("Containers") else {
                throw archiveError("guest_version_delete", "Version deletion refused to touch container data.", "GUEST_VERSION_CONTAINER_GUARD")
            }
            if FileManager.default.fileExists(atPath: safePath.resolvedURL.path) {
                try FileManager.default.removeItem(at: safePath.resolvedURL)
            }
        }

        versionsByID.removeValue(forKey: versionID)
        let remaining = versions(for: target.appID)
        if target.isActiveVersion, let fallback = remaining.first {
            versionsByID[fallback.id]?.isActiveVersion = true
        }
        await persist()
        return VersionDeletionReport(
            deletedVersionID: target.id, versionDisplay: target.displayVersion,
            containerDataPreserved: true, remainingVersionCount: remaining.count
        )
    }

    /// Creates a reversible data checkpoint before downgrading so an older executable can roll back safely.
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
            throw archiveError("guest_downgrade_prepare", "No currently active guest version was found for downgrade.", "GUEST_NO_ACTIVE_VERSION")
        }
        guard let target = versionsByID[targetVersionID], target.appID == appID else {
            throw archiveError("guest_downgrade_prepare", "Target guest version could not be found.", "GUEST_TARGET_VERSION_NOT_FOUND")
        }

        let checkpointID = UUID()
        let checkpointRelativePath = "Guests/\(appID.uuidString)/Checkpoints/\(checkpointID.uuidString)"
        var resolvedBytes = currentDataBytes

        if let sourceDir = sourceContainerDirectory, FileManager.default.fileExists(atPath: sourceDir.path) {
            let destinationDir: URL
            if let explicitDir = checkpointDirectory {
                destinationDir = explicitDir
            } else if let rootDir = fileStore?.rootDirectory {
                destinationDir = try SafePath.resolve(relativePath: checkpointRelativePath, inside: rootDir).resolvedURL
            } else {
                throw archiveError("guest_downgrade_prepare", "No checkpoint destination directory is configured for copying container files.", "GUEST_CHECKPOINT_DEST_MISSING")
            }
            let copiedBytes = try copyContainerDirectory(from: sourceDir, to: destinationDir, stage: "guest_downgrade_prepare")
            if resolvedBytes <= 0 { resolvedBytes = copiedBytes }
        }

        let checkpoint = GuestDataCheckpoint(
            id: checkpointID, appID: appID, containerID: containerID,
            sourceVersionDisplay: currentActive.displayVersion, targetVersionDisplay: target.displayVersion,
            checkpointRelativePath: checkpointRelativePath, byteCount: resolvedBytes, createdAt: now
        )
        checkpointsByID[checkpointID] = checkpoint
        await persist()
        return DowngradePreparation(checkpoint: checkpoint, previousVersionID: currentActive.id, targetVersionID: target.id, isReversible: true)
    }

    @discardableResult
    public func activateVersion(id versionID: UUID, for appID: UUID) async throws -> GuestInstalledVersion {
        guard let target = versionsByID[versionID], target.appID == appID else {
            throw archiveError("guest_version_activate", "Requested version is not installed for this guest app.", "GUEST_VERSION_NOT_FOUND")
        }
        for item in versions(for: appID) { versionsByID[item.id]?.isActiveVersion = (item.id == versionID) }
        await persist()
        return versionsByID[versionID] ?? target
    }

    public func checkpoints(for containerID: UUID) -> [GuestDataCheckpoint] {
        checkpointsByID.values.filter { $0.containerID == containerID }.sorted { $0.createdAt > $1.createdAt }
    }

    public func checkpoint(id checkpointID: UUID) -> GuestDataCheckpoint? { checkpointsByID[checkpointID] }

    public func rollbackDowngrade(
        using preparation: DowngradePreparation,
        appID: UUID
    ) async throws -> (restoredVersion: GuestInstalledVersion, checkpoint: GuestDataCheckpoint) {
        guard let checkpoint = checkpointsByID[preparation.checkpoint.id] else {
            throw VelaError(
                category: .restoreIncomplete, stage: "guest_downgrade_rollback",
                userSummary: "Pre-downgrade checkpoint is missing.",
                correctiveAction: "Inspect saved checkpoints and restore from a verified backup.",
                technicalCode: "GUEST_CHECKPOINT_MISSING", isRetryable: false
            )
        }
        let restored = try await activateVersion(id: preparation.previousVersionID, for: appID)
        return (restored, checkpoint)
    }

    // MARK: - Recover Unlinked Data

    public func registerUnlinkedCandidates(_ candidates: [UnlinkedDataCandidate]) {
        for candidate in candidates { unlinkedCandidatesByID[candidate.id] = candidate }
    }

    public func unlinkedCandidates() -> [UnlinkedDataCandidate] {
        unlinkedCandidatesByID.values.sorted { lhs, rhs in
            if lhs.lastModifiedAt != rhs.lastModifiedAt { return lhs.lastModifiedAt > rhs.lastModifiedAt }
            return lhs.folderDisplayName < rhs.folderDisplayName
        }
    }

    /// Scans `rootDirectory/Guests/` for real orphaned guest data folders whose app ID is not in
    /// `knownAppIDs`, computes real byte size and file count, registers them, and returns the candidates.
    public func scanUnlinkedDataCandidates(knownAppIDs: Set<String>) async throws -> [UnlinkedDataCandidate] {
        guard let rootDirectory = fileStore?.rootDirectory else { return [] }
        let guestsSafe = try SafePath.resolve(relativePath: "Guests", inside: rootDirectory)
        let fm = FileManager.default
        guard fm.fileExists(atPath: guestsSafe.resolvedURL.path) else { return [] }

        let knownNormalized = Set(knownAppIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let reserved: Set<String> = ["bookmarks", "recovery", "recoverystaging"]
        let existingIDByPath = Dictionary(unlinkedCandidatesByID.values.map { ($0.folderRelativePath, $0.id) }, uniquingKeysWith: { first, _ in first })

        var discovered: [UnlinkedDataCandidate] = []
        for appDir in subdirectories(in: guestsSafe.resolvedURL, fileManager: fm) {
            let appFolderName = appDir.lastPathComponent
            let lower = appFolderName.lowercased()
            guard !reserved.contains(lower), !knownNormalized.contains(lower) else { continue }

            let containerSubdirs = subdirectories(in: appDir.appendingPathComponent("Containers", isDirectory: true), fileManager: fm)
            let targets: [(url: URL, relPath: String, displayName: String, label: String)] = containerSubdirs.isEmpty
                ? [(appDir, "Guests/\(appFolderName)", appFolderName, "Orphaned guest data folder")]
                : containerSubdirs.map { ($0, "Guests/\(appFolderName)/Containers/\($0.lastPathComponent)", $0.lastPathComponent, "Orphaned container") }

            for item in targets {
                let stats = measureDirectory(at: item.url, fileManager: fm)
                let unit = stats.fileCount == 1 ? "file" : "files"
                discovered.append(UnlinkedDataCandidate(
                    id: existingIDByPath[item.relPath] ?? UUID(), folderRelativePath: item.relPath,
                    folderDisplayName: item.displayName, sizeBytes: stats.bytes,
                    lastModifiedAt: stats.latestModified, candidateAppBundleID: appFolderName,
                    evidenceDescription: "\(item.label) for removed app \(appFolderName) (\(stats.fileCount) \(unit)).",
                    isExternalProvider: false
                ))
            }
        }

        for candidate in discovered { unlinkedCandidatesByID[candidate.id] = candidate }
        return discovered.sorted { lhs, rhs in
            if lhs.lastModifiedAt != rhs.lastModifiedAt { return lhs.lastModifiedAt > rhs.lastModifiedAt }
            return lhs.folderRelativePath < rhs.folderRelativePath
        }
    }

    public func scanUnlinkedDataCandidates(knownAppIDs: Set<UUID>) async throws -> [UnlinkedDataCandidate] {
        try await scanUnlinkedDataCandidates(knownAppIDs: Set(knownAppIDs.map(\.uuidString)))
    }

    /// Safely copies an unlinked data folder into recovery staging without deleting the original.
    /// If the destination already exists or the provider is offline, preserves both copies untouched.
    public func stageUnlinkedRecovery(
        candidateID: UUID,
        destinationRelativePath: String,
        destinationExists: Bool,
        providerOnline: Bool
    ) throws -> UnlinkedDataRecoveryOutcome {
        guard let candidate = unlinkedCandidatesByID[candidateID] else {
            throw archiveError("unlinked_data_recover", "Unlinked storage folder candidate was not found.", "UNLINKED_CANDIDATE_NOT_FOUND")
        }
        _ = try SafePath.validatedRelativeComponents(from: destinationRelativePath)

        if candidate.isExternalProvider && !providerOnline {
            return .deferredProviderOffline(
                candidateID: candidate.id,
                reason: "The external storage provider is offline. Both copies remain untouched until it reconnects."
            )
        }

        let resolvedDestExists: Bool
        if destinationExists {
            resolvedDestExists = true
        } else if let rootDir = fileStore?.rootDirectory {
            let destSafe = try SafePath.resolve(relativePath: destinationRelativePath, inside: rootDir)
            resolvedDestExists = FileManager.default.fileExists(atPath: destSafe.resolvedURL.path)
        } else {
            resolvedDestExists = false
        }

        if resolvedDestExists {
            return .preservedBothCopiesOnConflict(
                candidateID: candidate.id,
                existingDestinationPath: destinationRelativePath,
                reason: "A folder already exists at the destination. Both copies were preserved with no automatic deletion."
            )
        }

        let safeName = SafePath.sanitizeDisplayFilename(candidate.folderDisplayName, fallback: "RecoveredData")
        let stagedPath = "RecoveryStaging/\(candidate.id.uuidString)/\(safeName)"

        if let rootDir = fileStore?.rootDirectory {
            let sourceSafe = try SafePath.resolve(relativePath: candidate.folderRelativePath, inside: rootDir)
            if FileManager.default.fileExists(atPath: sourceSafe.resolvedURL.path) {
                let stagedSafe = try SafePath.resolve(relativePath: stagedPath, inside: rootDir)
                _ = try copyContainerDirectory(from: sourceSafe.resolvedURL, to: stagedSafe.resolvedURL, stage: "unlinked_data_recover")
            }
        }

        stagedRecoveriesByCandidateID[candidate.id] = stagedPath
        return .stagedForRecovery(candidateID: candidate.id, stagedRelativePath: stagedPath, preservedOriginalCopy: true)
    }

    public func stagedRecoveryPath(for candidateID: UUID) -> String? { stagedRecoveriesByCandidateID[candidateID] }

    private func copyContainerDirectory(from sourceURL: URL, to destinationURL: URL, stage: String) throws -> Int64 {
        let fm = FileManager.default
        let canonicalSource = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalDest = destinationURL.standardizedFileURL.resolvingSymlinksInPath()
        guard canonicalSource.path != canonicalDest.path, !canonicalDest.path.hasPrefix(canonicalSource.path + "/") else {
            throw archiveError(stage, "Destination directory cannot be inside the source directory.", "GUEST_COPY_PATH_CONFLICT")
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
        return measureDirectory(at: canonicalDest, fileManager: fm).bytes
    }

    private func measureDirectory(at url: URL, fileManager: FileManager) -> (bytes: Int64, fileCount: Int, latestModified: Date) {
        var latest = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        guard let enumerator = fileManager.enumerator(
            at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        ) else {
            return (0, 0, latest)
        }
        var total: Int64 = 0
        var count = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
            count += 1
            if let modified = values.contentModificationDate, modified > latest { latest = modified }
        }
        return (total, count, latest)
    }

    private func subdirectories(in url: URL, fileManager: FileManager) -> [URL] {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
              let children = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private func archiveError(_ stage: String, _ summary: String, _ code: String) -> VelaError {
        VelaError.archiveUnsafe(stage: stage, summary: summary, code: code)
    }

    private func persist() async {
        guard let fileStore else { return }
        let snapshot = PersistedGuestVersionSnapshot(versions: Array(versionsByID.values), checkpoints: Array(checkpointsByID.values))
        try? await fileStore.save(snapshot, to: persistencePath)
    }
}
