import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem
import VelaSigning

/// Encrypted local backup & staged restore preview screen using `EncryptedBackupEngine`.
/// Previews per-app recoverability, excludes credentials & pairing by default, and keeps
/// original archives and app data untouched on wrong password or unsupported format.
public struct BackupRestoreView: View {
    @Environment(\.colorScheme) private var colorScheme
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
        return coordinator.backupEngine.previewBackup(
            for: visibleApps,
            availablePackageDigests: availableArchiveDigests
        )
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        List {
            Section {
                VelaStatusBanner(
                    "Credentials & Pairing Excluded",
                    message: "Encrypted backups exclude signing keys, passwords, and device-bound pairing records by default.",
                    systemImage: "lock.shield",
                    tone: .positive
                )
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
            }

            if let feedback {
                Section {
                    Group {
                        switch feedback.message {
                        case .localized(let resource):
                            VelaStatusBanner(resource, tone: feedback.tone)
                        case .verbatim(let text):
                            VelaStatusBanner(verbatim: text, tone: feedback.tone)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }

            if let preview = stagedRestorePreview {
                BackupStagedRestoreSection(
                    preview: preview,
                    palette: palette,
                    onDiscard: {
                        stagedRestorePreview = nil
                        stagedRestoreBundle = nil
                    },
                    onCommitRestore: {
                        commitStagedRestore()
                    }
                )
            }

            createBackupSection()
            BackupRecoverabilityPreviewSection(items: backupPreviewItems, palette: palette)
            importRestoreSection()
            BackupSavedSnapshotsSection(
                snapshots: coordinator.backupSnapshots,
                palette: palette
            ) { snapshotID in
                Task {
                    await coordinator.backupEngine.deleteSnapshot(id: snapshotID)
                    coordinator.backupSnapshots = await coordinator.backupEngine.listSnapshots()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Backups & Restore")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(
            isPresented: $isExportingBackup,
            item: exportedArchive,
            contentTypes: backupContentTypes,
            defaultFilename: "VelaBackup.velabackup"
        ) { result in
            if case .success = result {
                feedback = BackupFeedbackBanner(
                    message: .localized(LocalizedStringResource("Encrypted backup exported.", comment: "Success banner after exporting .velabackup.")),
                    tone: .positive
                )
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
        .alert("Decrypt Backup", isPresented: $isImportPasswordPromptPresented) {
            SecureField("Backup password", text: $importPassword)
            Button("Preview Restore") {
                Task { await decryptStagedBackup() }
            }
            .disabled(isWorking)
            Button("Cancel", role: .cancel) {
                pendingImportData = nil
                importPassword = ""
            }
        } message: {
            Text(
                "Enter the backup password to preview recoverable apps before changing anything on this device. Wrong passwords leave the original archive untouched.",
                comment: "Alert message when unlocking an encrypted backup for staged preview."
            )
        }
    }

    private func createBackupSection() -> some View {
        Section {
            SecureField("Backup password (min 8 characters)", text: $exportPassword)
            SecureField("Confirm backup password", text: $confirmPassword)

            Button {
                Task { await createAndExportEncryptedBackup() }
            } label: {
                Label("Create & Export Encrypted Backup", systemImage: "lock.doc")
            }
            .frame(minHeight: 44)
            .disabled(isWorking || exportPassword.count < 8 || exportPassword != confirmPassword)
        } header: {
            Text("Create Encrypted Backup", comment: "Section header to create a password-protected local backup.")
        } footer: {
            Text(
                "Protected with AES-GCM encryption and PBKDF2-SHA256 key derivation. Keep your password safe; Vela cannot recover forgotten backup passwords.",
                comment: "Footer describing encryption guarantees for Vela backups."
            )
        }
    }

    private func importRestoreSection() -> some View {
        Section {
            Button {
                isImportingBackup = true
            } label: {
                Label("Import Backup File (.velabackup)", systemImage: "square.and.arrow.down")
            }
            .frame(minHeight: 44)
        } header: {
            Text("Restore from Backup", comment: "Section header for importing an encrypted backup archive.")
        }
    }

    private func refreshBackupInventory() async {
        let visibleApps = coordinator.library.records.filter { !$0.isHidden }
        availableArchiveDigests = await BackupArchiveLoader.existingArchiveDigests(
            for: visibleApps,
            fileStore: coordinator.fileStore
        )
        coordinator.backupSnapshots = await coordinator.backupEngine.listSnapshots()
    }

    private func consumePendingBackupFileIfNeeded() async {
        guard let url = coordinator.pendingImportedFileURL,
              url.pathExtension.lowercased() == "velabackup" else { return }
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
            let packagesByDigest = await BackupArchiveLoader.loadVerifiedPackages(
                for: visibleApps,
                fileStore: coordinator.fileStore
            )
            let loadedDigests = Set(packagesByDigest.keys)
            availableArchiveDigests = loadedDigests
            let previewItems = backupEngine.previewBackup(
                for: visibleApps,
                availablePackageDigests: loadedDigests
            )
            let entries = visibleApps.map { app in
                let item = previewItems.first { $0.appID == app.id }
                return BackupAppEntry(
                    appID: app.id,
                    bundleIdentifier: app.bundleIdentifier,
                    displayName: app.displayName,
                    version: app.version,
                    origin: app.origin,
                    signingTeamID: app.signingTeamID,
                    recoverability: item?.recoverability ?? .originalFileNeeded,
                    packageDigestSHA256: item?.packageDigestSHA256
                )
            }

            let outcome = try await backupEngine.recordDeduplicatedSnapshot(
                apps: entries,
                packagesByDigest: packagesByDigest,
                sourceDeviceIDHash: deviceIDHash
            )
            coordinator.backupSnapshots = await backupEngine.listSnapshots()
            let bundle = BackupPayloadBundle(
                manifest: outcome.manifest,
                embeddedPackagesByDigest: packagesByDigest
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
                    archiveData: data,
                    password: password,
                    targetDeviceIDHash: deviceIDHash,
                    activeTeamID: activeTeamID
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

    private func commitStagedRestore() {
        guard let bundle = stagedRestoreBundle else { return }
        for entry in bundle.manifest.apps {
            let record = AppRecord(
                id: entry.appID,
                bundleIdentifier: entry.bundleIdentifier,
                displayName: entry.displayName,
                copyKind: .inactiveBackup,
                version: entry.version,
                origin: AppOriginProvenance(kind: .restoredBackup, sourceID: entry.origin.sourceID, sourceDomain: entry.origin.sourceDomain),
                signingTeamID: entry.signingTeamID,
                backupSnapshotID: bundle.manifest.snapshotID
            )
            coordinator.library.upsert(record)
        }
        stagedRestorePreview = nil
        stagedRestoreBundle = nil
        pendingImportData = nil
        feedback = BackupFeedbackBanner(
            message: .localized(LocalizedStringResource("Staged backup records restored into Library.", comment: "Success banner after confirming restore.")),
            tone: .positive
        )
    }
}
