import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaGuests

/// Per-app storage breakdown, opt-in cache cleanup with honest partial outcome reporting,
/// real unlinked data scan & non-destructive `Stage Recovery`, explicit per-app `Delete Files`,
/// and clear Remove Record vs Delete Files vs Uninstall guide.
public struct StorageManagementView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale

    @State private var isAutoCleanOptIn: Bool = false
    @State private var cleanupPreview: CacheCleanupPreview? = nil
    @State private var lastCleanupReport: CacheCleanupReport? = nil
    @State private var cacheRelativePathByItemID: [UUID: String] = [:]
    @State private var recoveryStatus: StorageRecoveryBanner? = nil
    @State private var storedFileAppIDs: Set<UUID> = []
    @State private var pendingDeleteFilesApp: AppRecord? = nil
    @State private var fileDeletionStatus: StorageRecoveryBanner? = nil

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) { self.coordinator = coordinator }
    private var visibleApps: [AppRecord] { coordinator.library.records.filter { !$0.isHidden } }

    public var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)

        List {
            volumeOverviewSection(palette: palette)
            cacheCleanupSection(palette: palette)
            unlinkedDataSection(palette: palette)
            perAppBreakdownSection(palette: palette)
            actionDistinctionSection(palette: palette)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(palette.isOLEDBlack ? .hidden : .automatic)
        .background(palette.isOLEDBlack ? palette.groupedBackground : Color.clear)
        .velaScrollEdgeFade()
        .navigationTitle("Storage Management")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadStorageDiagnostics() }
        .confirmationDialog("Delete Stored Files?", item: $pendingDeleteFilesApp, titleVisibility: .visible) { app in
            Button("Delete Files", role: .destructive) { Task { await deleteFiles(for: app) } }
            Button("Cancel", role: .cancel) {}
        } message: { app in
            Text("Deletes archived IPA and icon files stored inside Vela for \(app.displayName). Installed Home Screen apps remain untouched.", comment: "Confirmation dialog message before deleting locally stored IPA and icon files for an app.")
        }
    }

    private func volumeOverviewSection(palette: VelaPalette) -> some View {
        let trackedBytes = visibleApps.compactMap(\.version.sizeBytes).reduce(0, +)
        return Section {
            if let freeBytes = coordinator.systemHealthSnapshot?.availableDiskBytes {
                AdaptiveDetailRow("Available Device Storage", verbatimValue: freeBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
            }
            AdaptiveDetailRow("Tracked Packages", verbatimValue: trackedBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
        } header: {
            Text("Storage Overview", comment: "Section header for device free space and tracked app sizes.")
        }
    }

    private func cacheCleanupSection(palette: VelaPalette) -> some View {
        Section {
            Toggle("Automatic Idle Cache Cleanup", isOn: $isAutoCleanOptIn)
                .onChange(of: isAutoCleanOptIn) { _, newValue in
                    Task {
                        await coordinator.cacheCleanup.setAutoCleanOptIn(newValue)
                        await refreshCleanupPreview()
                    }
                }

            if let preview = cleanupPreview {
                AdaptiveDetailRow("Recoverable Cache", verbatimValue: preview.totalRecoverableBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
                AdaptiveDetailRow("Eligible Containers", verbatimValue: "\(preview.eligibleItems.count)")
                if !preview.skippedActiveSessions.isEmpty {
                    AdaptiveDetailRow("Skipped (Active Session)", verbatimValue: "\(preview.skippedActiveSessions.count)")
                }
                if !preview.unavailableExternalFolders.isEmpty {
                    AdaptiveDetailRow("Unavailable External Folders", verbatimValue: "\(preview.unavailableExternalFolders.count)")
                }
            }

            if let report = lastCleanupReport {
                VelaStatusBanner(
                    verbatim: report.summaryText,
                    message: "Documents, saved sign-ins, and version checkpoints were preserved.",
                    systemImage: "sparkles",
                    tone: report.unavailableCount > 0 ? .attention : .positive
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            Button { Task { await runEligibleCacheCleanup() } } label: {
                Label("Clean Eligible Caches", systemImage: "trash.slash")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled((cleanupPreview?.eligibleItems.isEmpty ?? true))
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        } header: {
            Text("Opt-In Cache Cleanup", comment: "Section header for opt-in cache cleanup controls.")
        } footer: {
            Text("Automatic cleanup stays off until enabled. Active guest sessions and unreachable external folders are skipped and reported separately.", comment: "Footer explaining cache cleanup safety guarantees.")
        }
    }

    private func unlinkedDataSection(palette: VelaPalette) -> some View {
        Section {
            if let recoveryStatus {
                storageBannerRow(recoveryStatus)
            }

            if coordinator.unlinkedDataCandidates.isEmpty {
                Text("No unlinked data folders detected.", comment: "Empty state when no orphaned data folders need recovery.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
            } else {
                ForEach(coordinator.unlinkedDataCandidates) { candidate in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(verbatim: candidate.folderDisplayName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryForeground)
                            Spacer()
                            Text(candidate.sizeBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(palette.secondaryForeground)
                        }
                        Text(verbatim: candidate.evidenceDescription)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryForeground)
                            .fixedSize(horizontal: false, vertical: true)

                        Button("Stage Recovery") { Task { await stageRecovery(for: candidate) } }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.capsule)
                            .frame(minHeight: 44)
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            Text("Recover Unlinked Data", comment: "Section header for staging unlinked data folders without auto-deletion.")
        } footer: {
            Text("Staging copies unlinked folders safely without automatic deletion. If a destination already exists, Vela preserves both copies.", comment: "Safety footer explaining non-destructive unlinked data recovery.")
        }
    }

    private func perAppBreakdownSection(palette: VelaPalette) -> some View {
        Section {
            if let fileDeletionStatus {
                storageBannerRow(fileDeletionStatus)
            }

            if visibleApps.isEmpty {
                Text("No apps stored in Library.", comment: "Empty state for per-app storage breakdown.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
            } else {
                ForEach(visibleApps) { app in
                    let hasLocalFiles = storedFileAppIDs.contains(app.id)
                    HStack(alignment: .center, spacing: 10) {
                        appBreakdownLabels(app, palette: palette)
                        Spacer(minLength: 8)
                        appBreakdownSize(app, palette: palette)
                        if hasLocalFiles {
                            Menu {
                                Button("Delete Files", systemImage: "trash", role: .destructive) { pendingDeleteFilesApp = app }
                            } label: {
                                Image(systemName: "ellipsis.circle").font(.body).foregroundStyle(palette.secondaryForeground)
                                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                            }
                            .accessibilityLabel(Text("App Storage Actions", comment: "VoiceOver label for the trailing actions menu on a per-app storage row."))
                        }
                    }
                    .padding(.vertical, 2)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if hasLocalFiles {
                            Button("Delete Files", systemImage: "trash", role: .destructive) { pendingDeleteFilesApp = app }
                        }
                    }
                }
            }
        } header: {
            Text("Per-App Breakdown", comment: "Section header listing storage per app in Library.")
        }
    }

    private func appBreakdownLabels(_ app: AppRecord, palette: VelaPalette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: app.displayName)
                .font(.subheadline)
                .foregroundStyle(palette.primaryForeground)
            Text(copyKindLabel(app.copyKind))
                .font(.caption)
                .foregroundStyle(palette.secondaryForeground)
        }
    }

    @ViewBuilder
    private func appBreakdownSize(_ app: AppRecord, palette: VelaPalette) -> some View {
        if let bytes = app.version.sizeBytes, bytes > 0 {
            Text(bytes.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(palette.secondaryForeground)
        } else {
            Text("Size unknown", comment: "Placeholder when an app package size is unknown.")
                .font(.caption)
                .foregroundStyle(palette.tertiaryForeground)
        }
    }

    private func storageBannerRow(_ banner: StorageRecoveryBanner) -> some View {
        Group {
            switch banner.message {
            case .localized(let resource): VelaStatusBanner(resource, tone: banner.tone)
            case .verbatim(let text): VelaStatusBanner(verbatim: text, tone: banner.tone)
            }
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func actionDistinctionSection(palette: VelaPalette) -> some View {
        Section {
            AdaptiveDetailRow("Remove Record", value: "Removes the entry from Vela's Library list while leaving saved files and Home Screen apps untouched.")
            AdaptiveDetailRow("Delete Files", value: "Deletes archived IPAs or signed output stored inside Vela without uninstalling Home Screen apps.")
            AdaptiveDetailRow("Uninstall", value: "Removes the installed app from this device's Home Screen and frees an active device slot.")
        } header: {
            Text("Storage Actions Explained", comment: "Section header explaining Remove Record vs Delete Files vs Uninstall.")
        }
    }

    private func loadStorageDiagnostics() async {
        isAutoCleanOptIn = await coordinator.cacheCleanup.isAutoCleanOptInEnabled
        await coordinator.refreshUnlinkedDataCandidates()
        await refreshStoredFileInventory()
        await refreshCleanupPreview()
    }

    private func refreshStoredFileInventory() async {
        var idsWithFiles: Set<UUID> = []
        for app in visibleApps where await coordinator.hasStoredLocalFiles(for: app.id) {
            idsWithFiles.insert(app.id)
        }
        storedFileAppIDs = idsWithFiles
    }

    private func deleteFiles(for app: AppRecord) async {
        do {
            let reclaimed = try await coordinator.deleteStoredFiles(for: app.id)
            await refreshStoredFileInventory()
            await refreshCleanupPreview()
            let formattedBytes = reclaimed.formatted(ByteCountFormatStyle(style: .file, locale: locale))
            fileDeletionStatus = StorageRecoveryBanner(
                message: .localized(LocalizedStringResource(
                    "Deleted stored files for \(app.displayName) (\(formattedBytes) freed).",
                    comment: "Success banner after deleting locally stored IPA/icon files. First value is app name, second is formatted byte count."
                )),
                tone: .positive
            )
        } catch let error as VelaError {
            fileDeletionStatus = StorageRecoveryBanner(message: .verbatim(error.userSummary), tone: .critical)
        } catch {
            fileDeletionStatus = StorageRecoveryBanner(message: .verbatim(error.localizedDescription), tone: .critical)
        }
    }

    private func buildCleanupItems() async -> ([CacheCleanupItem], [UUID: String]) {
        let rootDirectory = coordinator.fileStore.rootDirectory
        let containerInputs: [StorageCacheContainerInput] = visibleApps.flatMap { app in
            (coordinator.library.containersByAppID[app.id] ?? []).map {
                StorageCacheContainerInput(appName: app.displayName, isHidden: app.isHidden, container: $0)
            }
        }
        return await Task.detached(priority: .utility) {
            StorageCacheInspector.measureCacheEntries(rootDirectory: rootDirectory, containerInputs: containerInputs)
        }.value
    }

    private func refreshCleanupPreview() async {
        let (items, paths) = await buildCleanupItems()
        cacheRelativePathByItemID = paths
        cleanupPreview = await coordinator.cacheCleanup.previewCleanup(items: items)
    }

    private func runEligibleCacheCleanup() async {
        let (items, paths) = await buildCleanupItems()
        cacheRelativePathByItemID = paths
        let fileStore = coordinator.fileStore
        lastCleanupReport = await coordinator.cacheCleanup.executeCleanup(items: items) { item in
            guard let relativePath = paths[item.id] else { return false }
            let report = await fileStore.removeDisposableFile(at: relativePath, preservedPreviousGoodFile: true)
            return report.outcome == .removed
        }
        await refreshCleanupPreview()
    }

    private func stageRecovery(for candidate: UnlinkedDataCandidate) async {
        do {
            let outcome = try await coordinator.guestVersions.stageUnlinkedRecovery(
                candidateID: candidate.id,
                destinationRelativePath: "Recovered/\(candidate.id.uuidString)",
                destinationExists: false,
                providerOnline: !candidate.isExternalProvider
            )
            switch outcome {
            case .stagedForRecovery(_, let path, _):
                let isolatedPath = "\u{2066}\(path)\u{2069}"
                recoveryStatus = StorageRecoveryBanner(
                    message: .localized(LocalizedStringResource("Staged safely at \(isolatedPath). Original copy preserved.", comment: "Status banner after staging unlinked data recovery.")),
                    tone: .positive
                )
            case .preservedBothCopiesOnConflict(_, _, let reason), .deferredProviderOffline(_, let reason):
                recoveryStatus = StorageRecoveryBanner(message: .verbatim(reason), tone: .attention)
            }
        } catch let error as VelaError {
            recoveryStatus = StorageRecoveryBanner(message: .verbatim(error.userSummary), tone: .critical)
        } catch {
            recoveryStatus = StorageRecoveryBanner(message: .verbatim(error.localizedDescription), tone: .critical)
        }
    }

    private func copyKindLabel(_ kind: AppCopyKind) -> LocalizedStringResource {
        switch kind {
        case .savedFile: "Saved IPA File"
        case .signedOutput: "Signed Output"
        case .installedOnDevice: "Installed on Device"
        case .inactiveBackup: "Backup Snapshot"
        case .guestInVela: "Guest in Vela"
        }
    }
}
