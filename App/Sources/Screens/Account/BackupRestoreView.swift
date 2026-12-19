import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem
import VelaSigning

/// Encrypted local backup & staged restore screen using `EncryptedBackupEngine` and
/// `BackupRestoreHydrator`. Packages verified IPAs + on-device guest containers on export,
/// hydrates archives, icons, accent colors, and containers on restore, and tracks partial
/// `.restoreIncomplete` recovery without corrupting already-restored items.
public struct BackupRestoreView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var exportPassword: String = ""
    @State private var confirmPassword: String = ""
    @State private var exportedArchive: VelaBackupArchiveTransferable? = nil
    @State private var isExportingBackup: Bool = false
    @State private var isImportingBackup: Bool = false
    @State private var isWorking: Bool = false
    @State private var availableArchiveDigests: Set<String> = []
    @State private var pendingImportData: Data? = nil
    @State private var importPassword: String = ""
    @State private var isImportPasswordPromptPresented: Bool = false
    @State private var stagedRestorePreview: BackupRestorePreview? = nil
    @State private var stagedRestoreBundle: BackupPayloadBundle? = nil
    @State private var incompleteRestoreBundle: BackupPayloadBundle? = nil
    @State private var incompleteRestoreOutcome: BackupHydrationOutcome? = nil
    @State private var incompleteRestoreJobID: UUID? = nil
    @State private var feedback: BackupFeedbackBanner? = nil

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
    }

    private var backupContentTypes: [UTType] {
        [UTType("app.vela.backup"), UTType(filenameExtension: "velabackup"), .data].compactMap { $0 }
    }

    private var backupPreviewItems: [BackupAppPreviewItem] {
        let visibleApps = coordinator.library.records.filter { !$0.isHidden }
        return coordinator.backupEngine.previewBackup(for: visibleApps, availablePackageDigests: availableArchiveDigests)
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        List {
            if let feedback {
                BackupFeedbackSection(feedback: feedback)
            }

            if let outcome = incompleteRestoreOutcome, let bundle = incompleteRestoreBundle {
                let failedIDs = Set(outcome.failedAppIDs)
                let failedApps = bundle.manifest.apps.filter { failedIDs.contains($0.appID) }
                BackupIncompleteRestoreSection(
                    outcome: outcome,
                    failedApps: failedApps,
                    palette: palette,
                    isWorking: isWorking,
                    onRetryAll: { Task { await commitStagedRestore(retryAppIDs: failedIDs) } },
                    onRetryApp: { appID in Task { await commitStagedRestore(retryAppIDs: [appID]) } },
                    onDismiss: { clearIncompleteRestore() }
                )
            }

            if let preview = stagedRestorePreview, let bundle = stagedRestoreBundle {
                BackupStagedRestoreSection(
                    preview: preview,
                    embeddedPackageCount: bundle.embeddedPackagesByDigest.count,
                    guestDataAppCount: bundle.appDataBlobs.count,
                    palette: palette,
                    isWorking: isWorking,
                    onDiscard: { stagedRestorePreview = nil; stagedRestoreBundle = nil },
                    onCommitRestore: { Task { await commitStagedRestore(retryAppIDs: nil) } }
                )
            }

            BackupCreateSection(
                exportPassword: $exportPassword,
                confirmPassword: $confirmPassword,
                isWorking: isWorking,
                onCreateBackup: { Task { await createAndExportEncryptedBackup() } }
            )
            BackupRecoverabilityPreviewSection(items: backupPreviewItems, palette: palette)
            Section {
                Button { isImportingBackup = true } label: {
                    HStack(spacing: 12) {
                        VelaSettingsIconBadge(systemImage: "square.and.arrow.down.fill", color: .blue)
                        Text("Import Backup File (.velabackup)")
                            .foregroundStyle(palette.primaryForeground)
                        Spacer(minLength: 8)
                    }
                }
                .frame(minHeight: 44)
            } header: {
                Text("Restore from Backup", comment: "Section header for importing an encrypted backup archive.")
            } footer: {
                Text(
                    "Encrypted backups exclude signing keys, passwords, and device-bound pairing records by default.",
                    comment: "Privacy footer explaining what sensitive records are excluded from encrypted backups."
                )
            }
            BackupSavedSnapshotsSection(snapshots: coordinator.backupSnapshots, palette: palette) { snapshotID in
                Task {
                    await coordinator.backupEngine.deleteSnapshot(id: snapshotID)
                    coordinator.backupSnapshots = await coordinator.backupEngine.listSnapshots()
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(palette.isOLEDBlack ? .hidden : .automatic)
        .background(palette.isOLEDBlack ? palette.groupedBackground : Color.clear)
        .velaScrollEdgeFade()
        .navigationTitle("Backups & Restore")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $isExportingBackup, item: exportedArchive, contentTypes: backupContentTypes, defaultFilename: "VelaBackup.velabackup") { result in
            if case .success = result {
                feedback = BackupFeedbackBanner(message: .localized(LocalizedStringResource("Encrypted backup exported.", comment: "Success banner after exporting .velabackup.")), tone: .positive)
            } else if case .failure(let error) = result {
                feedback = BackupFeedbackBanner(message: .verbatim(error.localizedDescription), tone: .critical)
            }
            exportedArchive = nil
        }
        .fileImporter(isPresented: $isImportingBackup, allowedContentTypes: backupContentTypes) { result in
            Task { await loadBackupFile(from: result) }
        }
        .task {
            await refreshBackupInventory()
            await consumePendingBackupFileIfNeeded()
        }
        .onChange(of: coordinator.pendingImportedFileURL) { _, _ in
            Task { await consumePendingBackupFileIfNeeded() }
        }
        .alert("Decrypt Backup", isPresented: $isImportPasswordPromptPresented) {
            SecureField("Backup password", text: $importPassword)
            Button("Preview Restore") { Task { await decryptStagedBackup() } }.disabled(isWorking)
            Button("Cancel", role: .cancel) { pendingImportData = nil; importPassword = "" }
        } message: {
            Text("Enter the backup password to preview recoverable apps before changing anything on this device. Wrong passwords leave the original archive untouched.", comment: "Alert message when unlocking an encrypted backup for staged preview.")
        }
    }

    private func refreshBackupInventory() async {
        let visibleApps = coordinator.library.records.filter { !$0.isHidden }
        availableArchiveDigests = await BackupArchiveLoader.existingArchiveDigests(for: visibleApps, fileStore: coordinator.fileStore)
        coordinator.backupSnapshots = await coordinator.backupEngine.listSnapshots()
    }

    private func consumePendingBackupFileIfNeeded() async {
        guard let url = coordinator.pendingImportedFileURL, url.pathExtension.lowercased() == "velabackup" else { return }
        coordinator.pendingImportedFileURL = nil
        await loadBackupFile(from: .success(url))
    }

    private func createAndExportEncryptedBackup() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }

        let visibleApps = coordinator.library.records.filter { !$0.isHidden }
        let password = exportPassword
        let deviceIDHash = VelaDeviceIdentifier.stableHashedDeviceID()
        let backupEngine = coordinator.backupEngine

        do {
            let artifacts = try await BackupRestoreHydrator().prepareExportArtifacts(
                for: visibleApps,
                fileStore: coordinator.fileStore,
                containerStore: coordinator.guestContainers
            )
            let loadedDigests = Set(artifacts.embeddedPackagesByDigest.keys)
            availableArchiveDigests = loadedDigests
            let previewItems = backupEngine.previewBackup(for: visibleApps, availablePackageDigests: loadedDigests)
            let entries = visibleApps.map { app in
                let item = previewItems.first { $0.appID == app.id }
                return BackupAppEntry(
                    appID: app.id, bundleIdentifier: app.bundleIdentifier, displayName: app.displayName,
                    version: app.version, origin: app.origin, signingTeamID: app.signingTeamID,
                    recoverability: item?.recoverability ?? .originalFileNeeded,
                    packageDigestSHA256: item?.packageDigestSHA256,
                    dataFileHashes: artifacts.dataFileHashesByAppID[app.id] ?? [:]
                )
            }

            let outcome = try await backupEngine.recordDeduplicatedSnapshot(
                apps: entries,
                packagesByDigest: artifacts.embeddedPackagesByDigest,
                sourceDeviceIDHash: deviceIDHash
            )
            coordinator.backupSnapshots = await backupEngine.listSnapshots()
            let bundle = BackupPayloadBundle(
                manifest: outcome.manifest,
                appDataBlobs: artifacts.appDataBlobs,
                embeddedPackagesByDigest: artifacts.embeddedPackagesByDigest
            )
            let sealed = try await Task.detached(priority: .userInitiated) {
                try backupEngine.encryptBackup(bundle: bundle, password: password)
            }.value
            exportPassword = ""
            confirmPassword = ""
            exportedArchive = VelaBackupArchiveTransferable(data: sealed)
            isExportingBackup = true
        } catch let error as VelaError {
            feedback = BackupFeedbackBanner(message: .verbatim(error.userSummary), tone: .critical)
        } catch {
            feedback = BackupFeedbackBanner(message: .verbatim(error.localizedDescription), tone: .critical)
        }
    }

    private func loadBackupFile(from result: Result<URL, Error>) async {
        guard case .success(let url) = result else { return }
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                return try Data(contentsOf: url)
            }.value
            pendingImportData = data
            importPassword = ""
            isImportPasswordPromptPresented = true
        } catch {
            feedback = BackupFeedbackBanner(message: .verbatim(error.localizedDescription), tone: .critical)
        }
    }

    private func decryptStagedBackup() async {
        guard !isWorking, let data = pendingImportData else { return }
        isWorking = true
        defer { isWorking = false }

        let password = importPassword
        importPassword = ""
        let deviceIDHash = VelaDeviceIdentifier.stableHashedDeviceID()
        let activeTeamID = coordinator.signingIdentities.first?.teamID
        let backupEngine = coordinator.backupEngine

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try backupEngine.decryptAndPreviewRestore(
                    archiveData: data, password: password,
                    targetDeviceIDHash: deviceIDHash, activeTeamID: activeTeamID
                )
            }.value
            stagedRestorePreview = result.preview
            stagedRestoreBundle = result.bundle
            feedback = BackupFeedbackBanner(
                message: .localized(LocalizedStringResource("Backup decrypted for preview. Review items before restoring.", comment: "Success notice when a backup archive is decrypted for staged preview.")),
                tone: .positive
            )
        } catch let error as VelaError {
            feedback = BackupFeedbackBanner(
                message: .localized(LocalizedStringResource("\(error.userSummary) The original backup archive remains unchanged.", comment: "Error notice preserving original archive on decrypt failure.")),
                tone: .critical
            )
        } catch {
            feedback = BackupFeedbackBanner(
                message: .localized(LocalizedStringResource("Could not decrypt backup. Check your password; the original file was not modified.", comment: "Error message when wrong backup password is entered.")),
                tone: .critical
            )
        }
    }

    private func commitStagedRestore(retryAppIDs: Set<UUID>?) async {
        guard !isWorking else { return }
        let sourceBundle = retryAppIDs != nil ? (incompleteRestoreBundle ?? stagedRestoreBundle) : stagedRestoreBundle
        guard let bundle = sourceBundle else { return }

        isWorking = true
        defer { isWorking = false }

        let activeJob = prepareRestoreJob(for: bundle, retryAppIDs: retryAppIDs)
        coordinator.activity.upsertJob(activeJob)
        coordinator.refreshLibraryBanner()

        let outcome = await BackupRestoreHydrator().hydrateRestoredBackup(
            bundle: bundle, fileStore: coordinator.fileStore,
            containerStore: coordinator.guestContainers, library: coordinator.library, onlyAppIDs: retryAppIDs
        )
        coordinator.systemHealthSnapshot = await coordinator.healthGuard.captureSnapshot(for: coordinator.fileStore.rootDirectory)

        let priorFailed = Set(incompleteRestoreOutcome?.failedAppIDs ?? [])
        let attemptedIDs = retryAppIDs ?? Set(bundle.manifest.apps.map(\.appID))
        let remainingSet = priorFailed.subtracting(attemptedIDs).union(outcome.failedAppIDs)
        let remainingFailedIDs = bundle.manifest.apps.map(\.appID).filter { remainingSet.contains($0) }
        let totalApps = (incompleteRestoreOutcome?.restoredAppCount ?? 0) + outcome.restoredAppCount
        let totalArchives = (incompleteRestoreOutcome?.restoredArchiveCount ?? 0) + outcome.restoredArchiveCount
        let totalContainers = (incompleteRestoreOutcome?.restoredContainerCount ?? 0) + outcome.restoredContainerCount

        if remainingFailedIDs.isEmpty {
            coordinator.activity.upsertJob(activeJob.transitioning(to: .completed))
            stagedRestorePreview = nil; stagedRestoreBundle = nil; pendingImportData = nil
            clearIncompleteRestore()
            feedback = BackupFeedbackBanner(
                message: .localized(LocalizedStringResource("Restored \(totalApps) app(s), \(totalArchives) archive(s), and \(totalContainers) container(s).", comment: "Success banner after full backup hydration. First value is app count, second is verified IPA count, third is guest container count.")),
                tone: .positive
            )
        } else {
            let mergedOutcome = BackupHydrationOutcome(
                restoredAppCount: totalApps, restoredArchiveCount: totalArchives, restoredContainerCount: totalContainers,
                failedAppIDs: remainingFailedIDs, isIncomplete: true, diagnosticNotes: outcome.diagnosticNotes
            )
            let restoreError = VelaError(
                category: .restoreIncomplete, stage: "backup_restore",
                userSummary: outcome.diagnosticNotes.first ?? "Some backup items could not be restored.",
                correctiveAction: "Use Retry Restore to finish remaining items without touching already-restored apps.",
                technicalCode: "BACKUP_RESTORE_INCOMPLETE", isRetryable: true
            )
            coordinator.activity.upsertJob(activeJob.transitioning(to: .restoreIncomplete, error: restoreError))
            stagedRestorePreview = nil; stagedRestoreBundle = nil
            incompleteRestoreBundle = bundle; incompleteRestoreOutcome = mergedOutcome; incompleteRestoreJobID = activeJob.id
            feedback = BackupFeedbackBanner(
                message: .localized(LocalizedStringResource("Restore finished with \(remainingFailedIDs.count) item(s) needing retry. Already-restored apps were preserved.", comment: "Attention banner when backup restore is partially incomplete. Value is number of failed apps.")),
                tone: .attention
            )
        }
        await refreshBackupInventory()
        coordinator.refreshLibraryBanner()
    }

    private func prepareRestoreJob(for bundle: BackupPayloadBundle, retryAppIDs: Set<UUID>?) -> JobRecord {
        if let jobID = incompleteRestoreJobID, let existing = coordinator.activity.job(id: jobID) {
            return existing.transitioning(to: .restoringData)
        }
        let targetedApps = retryAppIDs.map { ids in bundle.manifest.apps.filter { ids.contains($0.appID) } } ?? bundle.manifest.apps
        let single = targetedApps.count == 1 ? targetedApps.first : nil
        return JobRecord(
            appID: single?.appID,
            bundleIdentifier: single?.bundleIdentifier ?? bundle.manifest.apps.first?.bundleIdentifier ?? "app.vela.backup",
            appName: single?.displayName ?? "Vela Backup", outcome: .runInVela, stage: .restoringData,
            progress: .indeterminate(), isCancellable: false
        )
    }

    private func clearIncompleteRestore() {
        incompleteRestoreBundle = nil; incompleteRestoreOutcome = nil; incompleteRestoreJobID = nil
    }
}
