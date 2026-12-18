import CryptoKit
import Foundation
import VelaCore
import VelaDesignSystem
import VelaGuests
import VelaSigning

public struct GuestContainerBackupEntry: Sendable, Codable, Equatable {
    public let container: GuestContainer
    public let archiveZIPData: Data
    public let archiveSHA256: String
    public init(container: GuestContainer, archiveZIPData: Data, archiveSHA256: String) {
        self.container = container; self.archiveZIPData = archiveZIPData; self.archiveSHA256 = archiveSHA256
    }
}

public struct GuestContainerBackupBundle: Sendable, Codable, Equatable {
    public static let currentFormatVersion = 1
    public let formatVersion: Int
    public let appID: UUID
    public let activeContainerID: UUID?
    public let containers: [GuestContainerBackupEntry]
    public init(formatVersion: Int = currentFormatVersion, appID: UUID, activeContainerID: UUID?, containers: [GuestContainerBackupEntry]) {
        self.formatVersion = formatVersion; self.appID = appID; self.activeContainerID = activeContainerID; self.containers = containers
    }
}

public struct BackupExportArtifacts: Sendable {
    public let appDataBlobs: [UUID: Data]
    public let dataFileHashesByAppID: [UUID: [String: String]]
    public let embeddedPackagesByDigest: [String: Data]
    public let restorableGuestContainersByAppID: [UUID: [GuestContainer]]
    public init(
        appDataBlobs: [UUID: Data], dataFileHashesByAppID: [UUID: [String: String]],
        embeddedPackagesByDigest: [String: Data], restorableGuestContainersByAppID: [UUID: [GuestContainer]]
    ) {
        self.appDataBlobs = appDataBlobs; self.dataFileHashesByAppID = dataFileHashesByAppID
        self.embeddedPackagesByDigest = embeddedPackagesByDigest; self.restorableGuestContainersByAppID = restorableGuestContainersByAppID
    }
}

public struct BackupHydrationOutcome: Sendable, Equatable {
    public let restoredAppCount: Int
    public let restoredArchiveCount: Int
    public let restoredContainerCount: Int
    public let failedAppIDs: [UUID]
    public let isIncomplete: Bool
    public let diagnosticNotes: [String]
    public init(
        restoredAppCount: Int, restoredArchiveCount: Int, restoredContainerCount: Int,
        failedAppIDs: [UUID], isIncomplete: Bool, diagnosticNotes: [String]
    ) {
        self.restoredAppCount = max(0, restoredAppCount); self.restoredArchiveCount = max(0, restoredArchiveCount)
        self.restoredContainerCount = max(0, restoredContainerCount); self.failedAppIDs = failedAppIDs
        self.isIncomplete = isIncomplete; self.diagnosticNotes = diagnosticNotes
    }
}

/// Packages verified local IPAs & on-device guest containers for encrypted backup export,
/// and safely hydrates verified IPAs, extracted icons, accent tints, and guest containers on restore.
public struct BackupRestoreHydrator: Sendable {
    private struct HydratedPackageMetadata: Sendable {
        let archiveRelativePath: String
        let iconRelativePath: String?
        let iconAccentHex: String?
    }

    public init() {}

    /// Collects verified `.ipa` payloads and `.onThisDevice` guest containers for visible apps.
    /// Strictly excludes hidden apps, Keychain credentials, pairing blobs, and external folders.
    public func prepareExportArtifacts(
        for apps: [AppRecord], fileStore: AtomicFileStore, containerStore: GuestContainerStore
    ) async throws -> BackupExportArtifacts {
        var appDataBlobs: [UUID: Data] = [:]
        var dataFileHashesByAppID: [UUID: [String: String]] = [:]
        var embeddedPackagesByDigest: [String: Data] = [:]
        var restorableContainersByAppID: [UUID: [GuestContainer]] = [:]
        let zipWriter = ZIPArchiveWriter()

        for app in apps where !app.isHidden {
            if let archivePath = Self.resolvedArchiveRelativePath(for: app),
               let archiveData = try? await fileStore.loadRawData(from: archivePath) {
                let actualDigest = Self.sha256Hex(archiveData)
                let expected = app.version.sha256Digest?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let expected, !expected.isEmpty {
                    if actualDigest == expected.lowercased(), embeddedPackagesByDigest[expected] == nil {
                        embeddedPackagesByDigest[expected] = archiveData
                    }
                } else if embeddedPackagesByDigest[actualDigest] == nil {
                    embeddedPackagesByDigest[actualDigest] = archiveData
                }
            }

            let localContainers = await containerStore.containers(for: app.id).filter { !$0.storageLocation.isExternal }
            guard !localContainers.isEmpty else { continue }
            let activeID = await containerStore.activeSelection(for: app.id)?.id
            var backupEntries: [GuestContainerBackupEntry] = []
            var sanitizedList: [GuestContainer] = []
            var hashes: [String: String] = [:]

            for container in localContainers {
                guard case .onThisDevice(let relativePath) = container.storageLocation else { continue }
                let safeDir = try SafePath.resolve(relativePath: relativePath, inside: fileStore.rootDirectory)
                let zipData = try Self.archiveDirectoryIfPresent(at: safeDir.resolvedURL, writer: zipWriter)
                let zipDigest = zipData.isEmpty ? "" : Self.sha256Hex(zipData)
                let sanitized = Self.sanitizedLocalContainer(from: container, appID: app.id)
                sanitizedList.append(sanitized)
                backupEntries.append(GuestContainerBackupEntry(container: sanitized, archiveZIPData: zipData, archiveSHA256: zipDigest))
                if !zipDigest.isEmpty { hashes["container:\(sanitized.id.uuidString)"] = zipDigest }
            }

            guard !backupEntries.isEmpty else { continue }
            let resolvedActiveID = sanitizedList.contains { $0.id == activeID } ? activeID : sanitizedList.first?.id
            let encoded = try Self.makeEncoder().encode(GuestContainerBackupBundle(appID: app.id, activeContainerID: resolvedActiveID, containers: backupEntries))
            appDataBlobs[app.id] = encoded
            hashes["bundle"] = Self.sha256Hex(encoded)
            dataFileHashesByAppID[app.id] = hashes
            restorableContainersByAppID[app.id] = sanitizedList
        }

        return BackupExportArtifacts(
            appDataBlobs: appDataBlobs, dataFileHashesByAppID: dataFileHashesByAppID,
            embeddedPackagesByDigest: embeddedPackagesByDigest, restorableGuestContainersByAppID: restorableContainersByAppID
        )
    }

    /// Hydrates verified IPAs, extracted icons & accent colors, guest containers, and library records.
    /// Partial per-app failures leave already-restored items intact and report exact `failedAppIDs`.
    public func hydrateRestoredBackup(
        bundle: BackupPayloadBundle, fileStore: AtomicFileStore,
        containerStore: GuestContainerStore, library: LibraryStore, onlyAppIDs: Set<UUID>? = nil
    ) async -> BackupHydrationOutcome {
        let targets = onlyAppIDs.map { ids in bundle.manifest.apps.filter { ids.contains($0.appID) } } ?? bundle.manifest.apps
        let packagesByLowerDigest = Dictionary(
            bundle.embeddedPackagesByDigest.map { ($0.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )

        var hydratedPackageMeta: [String: HydratedPackageMetadata] = [:]
        var (restoredAppCount, restoredArchiveCount, restoredContainerCount) = (0, 0, 0)
        var failedAppIDs: [UUID] = []
        var diagnosticNotes: [String] = []
        let (extractor, iconExtractor, colorExtractor) = (ZIPArchiveExtractor(), IPAIconExtractor(), ArtworkColorExtractor())

        for entry in targets {
            var appFailed = false
            var hydratedMeta: HydratedPackageMetadata?

            if let rawDigest = entry.packageDigestSHA256?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDigest.isEmpty {
                let lowerDigest = rawDigest.lowercased()
                if let cached = hydratedPackageMeta[lowerDigest] {
                    hydratedMeta = cached
                } else if let packageBytes = packagesByLowerDigest[lowerDigest] {
                    do {
                        let meta = try await hydratePackageBlob(
                            packageBytes, expectedDigest: lowerDigest, fileStore: fileStore,
                            iconExtractor: iconExtractor, colorExtractor: colorExtractor
                        )
                        hydratedPackageMeta[lowerDigest] = meta
                        hydratedMeta = meta
                        restoredArchiveCount += 1
                    } catch {
                        appFailed = true
                        diagnosticNotes.append("\(entry.displayName): \(error.localizedDescription)")
                    }
                } else if entry.recoverability == .packageIncluded {
                    appFailed = true
                    diagnosticNotes.append("\(entry.displayName): Embedded IPA package payload is missing from backup.")
                }
            }

            var appRestoredContainerCount = 0
            var restoredActiveContainerID: UUID?
            if !appFailed, let dataBlob = bundle.appDataBlobs[entry.appID] {
                do {
                    let result = try await hydrateGuestContainers(
                        from: dataBlob, expectedHashes: entry.dataFileHashes, appID: entry.appID,
                        containerStore: containerStore, extractor: extractor
                    )
                    appRestoredContainerCount = result.restoredCount
                    restoredActiveContainerID = result.activeContainerID
                    restoredContainerCount += result.restoredCount
                } catch {
                    appFailed = true
                    diagnosticNotes.append("\(entry.displayName): \(error.localizedDescription)")
                }
            }

            if appFailed {
                failedAppIDs.append(entry.appID)
                continue
            }

            let copyKind: AppCopyKind = appRestoredContainerCount > 0 ? .guestInVela : (hydratedMeta != nil ? .savedFile : .inactiveBackup)
            let updatedContainers = await containerStore.containers(for: entry.appID)
            let activeContainer = await containerStore.activeSelection(for: entry.appID) ?? updatedContainers.first(where: \.isDefault) ?? updatedContainers.first

            let finalMeta = hydratedMeta
            let finalActiveContainerID = restoredActiveContainerID
            await MainActor.run {
                let existing = library.record(id: entry.appID)
                let record = AppRecord(
                    id: entry.appID, bundleIdentifier: entry.bundleIdentifier, displayName: entry.displayName,
                    copyKind: copyKind, version: entry.version,
                    origin: AppOriginProvenance(kind: .restoredBackup, sourceID: entry.origin.sourceID, sourceDomain: entry.origin.sourceDomain),
                    isHostApp: existing?.isHostApp ?? false, isHidden: existing?.isHidden ?? false,
                    signingTeamID: entry.signingTeamID,
                    archiveRelativePath: finalMeta?.archiveRelativePath ?? existing?.archiveRelativePath,
                    iconRelativePath: finalMeta?.iconRelativePath ?? existing?.iconRelativePath,
                    iconAccentHex: finalMeta?.iconAccentHex ?? existing?.iconAccentHex,
                    activeGuestContainerID: finalActiveContainerID ?? activeContainer?.id,
                    backupSnapshotID: bundle.manifest.snapshotID
                )
                library.upsert(record)
                if !updatedContainers.isEmpty { library.containersByAppID[entry.appID] = updatedContainers }
                if let activeContainer { library.activeContainerNameByAppID[entry.appID] = activeContainer.name }
            }
            restoredAppCount += 1
        }

        return BackupHydrationOutcome(
            restoredAppCount: restoredAppCount, restoredArchiveCount: restoredArchiveCount,
            restoredContainerCount: restoredContainerCount, failedAppIDs: failedAppIDs,
            isIncomplete: !failedAppIDs.isEmpty, diagnosticNotes: diagnosticNotes
        )
    }

    private func hydratePackageBlob(
        _ bytes: Data, expectedDigest: String, fileStore: AtomicFileStore,
        iconExtractor: IPAIconExtractor, colorExtractor: ArtworkColorExtractor
    ) async throws -> HydratedPackageMetadata {
        guard Self.isSafeHexDigest(expectedDigest) else {
            throw VelaError.archiveUnsafe(stage: "backup_restore", summary: "Invalid package SHA-256 digest in backup.", code: "BACKUP_INVALID_DIGEST")
        }
        guard Self.sha256Hex(bytes) == expectedDigest else {
            throw VelaError.archiveUnsafe(stage: "backup_restore", summary: "Package integrity check failed during restore.", code: "BACKUP_PACKAGE_SHA256_MISMATCH")
        }

        let archiveRelPath = "Library/Archives/\(expectedDigest).ipa"
        _ = try SafePath.resolve(relativePath: archiveRelPath, inside: fileStore.rootDirectory)
        try await fileStore.saveRawData(bytes, to: archiveRelPath)

        var iconRelPath: String?
        var accentHex: String?
        if case .extracted(let pngData, _, _, _) = try? iconExtractor.extractPrimaryIcon(from: bytes) {
            let candidateIconPath = "Library/Icons/\(expectedDigest).png"
            if (try? SafePath.resolve(relativePath: candidateIconPath, inside: fileStore.rootDirectory)) != nil {
                try? await fileStore.saveRawData(pngData, to: candidateIconPath)
                iconRelPath = candidateIconPath
                accentHex = colorExtractor.extractDominantHex(from: pngData)
            }
        }
        return HydratedPackageMetadata(archiveRelativePath: archiveRelPath, iconRelativePath: iconRelPath, iconAccentHex: accentHex)
    }

    private func hydrateGuestContainers(
        from dataBlob: Data, expectedHashes: [String: String], appID: UUID,
        containerStore: GuestContainerStore, extractor: ZIPArchiveExtractor
    ) async throws -> (restoredCount: Int, activeContainerID: UUID?) {
        if let expectedBundleHash = expectedHashes["bundle"], Self.sha256Hex(dataBlob) != expectedBundleHash.lowercased() {
            throw VelaError.archiveUnsafe(stage: "backup_restore", summary: "Guest data bundle digest mismatch.", code: "BACKUP_DATA_BUNDLE_MISMATCH")
        }
        let bundle = try Self.makeDecoder().decode(GuestContainerBackupBundle.self, from: dataBlob)
        guard bundle.appID == appID else {
            throw VelaError.archiveUnsafe(stage: "backup_restore", summary: "Guest data bundle app identifier mismatch.", code: "BACKUP_DATA_APP_MISMATCH")
        }

        var count = 0
        for item in bundle.containers where !item.container.storageLocation.isExternal {
            if let existing = await containerStore.container(id: item.container.id), existing.isLockedByActiveSession {
                throw VelaError(
                    category: .restoreIncomplete, stage: "backup_restore",
                    userSummary: "\(existing.name) is open in an active guest session and was not overwritten.",
                    correctiveAction: "Close the active session and retry restore.",
                    technicalCode: "BACKUP_CONTAINER_LOCKED", isRetryable: true
                )
            }
            if !item.archiveZIPData.isEmpty {
                let actualZipHash = Self.sha256Hex(item.archiveZIPData)
                let expectedManifestHash = expectedHashes["container:\(item.container.id.uuidString)"]?.lowercased()
                guard actualZipHash == item.archiveSHA256.lowercased(),
                      expectedManifestHash == nil || actualZipHash == expectedManifestHash else {
                    throw VelaError.archiveUnsafe(stage: "backup_restore", summary: "Container archive integrity check failed.", code: "BACKUP_CONTAINER_SHA256_MISMATCH")
                }
            }
            let sanitized = Self.sanitizedLocalContainer(from: item.container, appID: appID)
            let restored = try await containerStore.restoreContainer(sanitized, makeActive: bundle.activeContainerID == sanitized.id)
            if !item.archiveZIPData.isEmpty {
                guard let targetDir = containerStore.containerDirectoryURL(appID: appID, containerID: restored.id) else {
                    throw VelaError.archiveUnsafe(stage: "backup_restore", summary: "Container destination directory could not be resolved.", code: "BACKUP_CONTAINER_DIR_INVALID")
                }
                try Self.extractArchiveData(item.archiveZIPData, to: targetDir, extractor: extractor)
            }
            count += 1
        }
        return (count, bundle.activeContainerID)
    }

    private static func sanitizedLocalContainer(from container: GuestContainer, appID: UUID) -> GuestContainer {
        GuestContainer(
            id: container.id, appID: appID, name: container.name,
            storageLocation: .onThisDevice(relativePath: "Guests/\(appID.uuidString)/Containers/\(container.id.uuidString)"),
            isDefault: container.isDefault, credentialGroupID: nil, isHiddenApp: false,
            createdAt: container.createdAt, lastUsedAt: container.lastUsedAt, isLockedByActiveSession: false
        )
    }

    private static func archiveDirectoryIfPresent(at directoryURL: URL, writer: ZIPArchiveWriter) throws -> Data {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directoryURL.path, isDirectory: &isDir), isDir.boolValue else { return Data() }
        let tempZipURL = FileManager.default.temporaryDirectory.appendingPathComponent("vela-container-\(UUID().uuidString).zip", isDirectory: false)
        defer { _ = AtomicFileStore.removeDisposableFile(at: tempZipURL, preservedPreviousGoodFile: true) }
        let summary = try writer.writeArchive(from: directoryURL, to: tempZipURL)
        return summary.entryCount == 0 ? Data() : try Data(contentsOf: tempZipURL)
    }

    private static func extractArchiveData(_ data: Data, to targetDir: URL, extractor: ZIPArchiveExtractor) throws {
        let tempZipURL = FileManager.default.temporaryDirectory.appendingPathComponent("vela-restore-\(UUID().uuidString).zip", isDirectory: false)
        defer { _ = AtomicFileStore.removeDisposableFile(at: tempZipURL, preservedPreviousGoodFile: true) }
        try data.write(to: tempZipURL, options: [.atomic])
        _ = try extractor.extract(archiveURL: tempZipURL, to: targetDir)
    }

    private static func resolvedArchiveRelativePath(for app: AppRecord) -> String? {
        if let rel = app.archiveRelativePath, !rel.isEmpty { return rel }
        if let digest = app.version.sha256Digest, !digest.isEmpty { return "Library/Archives/\(digest).ipa" }
        return nil
    }

    private static func isSafeHexDigest(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 128 && value.unicodeScalars.allSatisfy {
            ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x61 && $0.value <= 0x66)
        }
    }

    private static func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func makeEncoder() -> JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; e.dateEncodingStrategy = .iso8601; return e }
    private static func makeDecoder() -> JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
