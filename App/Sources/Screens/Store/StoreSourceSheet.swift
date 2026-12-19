import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaStore

/// Manages AltStore-compatible HTTPS sources, source folders, batch/per-source refreshes
/// with partial failure summaries, stale timestamps, and two-column domain change review.
public struct StoreSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private enum SourceValidationMessage: Equatable {
        case localized(LocalizedStringResource)
        case verbatim(String)
    }

    @State private var sourceURLInput: String = ""
    @State private var newFolderName: String = ""
    @State private var validationMessage: SourceValidationMessage? = nil
    @State private var pendingRemovalSource: RegisteredSourceDescriptor? = nil
    @State private var folderPendingRename: SourceFolder? = nil
    @State private var renameFolderDraft: String = ""
    @State private var folderPendingDeletion: SourceFolder? = nil

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme, mode: appearanceMode,
            contrast: colorSchemeContrast, reduceTransparency: reduceTransparency
        )

        NavigationStack {
            List {
                if let domainChange = coordinator.store.pendingDomainChange {
                    Section {
                        StoreDomainChangeCard(
                            comparison: domainChange, palette: palette,
                            onKeepPrevious: { Task { await coordinator.resolveDomainChange(trustNewOrigin: false) } },
                            onTrustNewOrigin: { Task { await coordinator.resolveDomainChange(trustNewOrigin: true) } }
                        )
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                    } header: {
                        Text("Domain Change Review", comment: "Section header for comparing an app's old and new source domains before trusting an update.")
                    }
                }
                if let batch = coordinator.store.lastBatchRefreshResult {
                    Section {
                        VelaStatusBanner(
                            verbatim: batch.summaryText,
                            message: batch.failedCount > 0 ? "Previously saved catalogs for failed sources remain intact." : "All sources refreshed cleanly.",
                            tone: batch.failedCount > 0 ? .attention : .positive,
                            actionTitle: batch.failedCount > 0 ? "Retry Failed" : nil
                        ) { Task { await retryFailedSources(from: batch) } }
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                    }
                }
                addSourceSection(palette: palette)
                foldersSection(palette: palette)
                registeredSourcesSection(palette: palette)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(palette.isOLEDBlack ? .hidden : .automatic)
            .background(palette.groupedBackground.ignoresSafeArea())
            .velaScrollEdgeFade()
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await refreshAllSources() }
                    } label: {
                        Label("Refresh All", systemImage: "arrow.clockwise")
                    }
                    .disabled(coordinator.store.registeredSources.isEmpty || coordinator.store.isRefreshingSources)
                }
            }
            .confirmationDialog("Remove source?", item: $pendingRemovalSource, titleVisibility: .visible) { source in
                Button("Remove \(source.displayName)", role: .destructive) { Task { await removeSource(source) } }
            } message: { source in
                Text(
                    "Removing \(source.displayName) clears its catalog from Store. Apps already in your Library remain untouched.",
                    comment: "Confirmation message when removing an AltStore-compatible source."
                )
            }
            .confirmationDialog("Delete this source folder?", item: $folderPendingDeletion, titleVisibility: .visible) { folder in
                Button("Delete \(folder.name)", role: .destructive) { Task { await deleteFolder(folder) } }
            } message: { folder in
                Text(
                    "Deleting \(folder.name) removes only the folder grouping. All registered sources remain intact.",
                    comment: "Confirmation message explaining deleting a source folder does not remove sources."
                )
            }
            .alert("Rename Folder", item: $folderPendingRename) { folder in
                TextField("Folder name", text: $renameFolderDraft)
                Button("Save") { Task { await renameFolder(folder, to: renameFolderDraft) } }
                Button("Cancel", role: .cancel) {}
            } message: { folder in
                Text("Enter a new name for \(folder.name).", comment: "Alert prompt for renaming a Store source folder.")
            }
            .task { await syncEngineFromStoreState() }
        }
    }

    private func addSourceSection(palette: VelaPalette) -> some View {
        Section {
            TextField("https://example.com/apps.json", text: $sourceURLInput)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .environment(\.layoutDirection, .leftToRight)

            if let validationMessage {
                Group {
                    switch validationMessage {
                    case .localized(let resource): Text(resource)
                    case .verbatim(let text): Text(verbatim: text)
                    }
                }
                .font(.footnote)
                .foregroundStyle(palette.criticalForeground)
                .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                Task { await addValidatedSource() }
            } label: {
                Label("Add HTTPS Source", systemImage: "plus.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.brandAccent)
            }
            .disabled(sourceURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } header: {
            Text("Add Source", comment: "Section header to register a new HTTPS source feed.")
        } footer: {
            Text(
                "Only public HTTPS source URLs are accepted. Local, private-network, and plain HTTP links are blocked.",
                comment: "Security footer explaining HTTPS and SSRF validation for sources."
            )
        }
    }

    private func foldersSection(palette: VelaPalette) -> some View {
        Section {
            ForEach(coordinator.store.sourceFolders) { folder in
                StoreFolderRow(
                    folder: folder,
                    palette: palette,
                    onRename: {
                        renameFolderDraft = folder.name
                        folderPendingRename = folder
                    },
                    onDelete: { folderPendingDeletion = folder }
                )
            }

            HStack(spacing: 10) {
                TextField("New folder name", text: $newFolderName)
                Button("Add Folder") {
                    let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    newFolderName = ""
                    Task { await createFolder(named: trimmed) }
                }
                .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } header: {
            Text("Source Folders", comment: "Section header for organizing Store sources into folders.")
        }
    }

    private func registeredSourcesSection(palette: VelaPalette) -> some View {
        Section {
            if coordinator.store.registeredSources.isEmpty {
                Text("No sources added yet.", comment: "Empty placeholder when no Store sources are registered.")
                    .foregroundStyle(palette.secondaryForeground)
            } else {
                ForEach(coordinator.store.registeredSources) { source in
                    StoreRegisteredSourceRow(
                        source: source,
                        feed: coordinator.store.feedsBySourceID[source.id],
                        folders: coordinator.store.sourceFolders,
                        isRefreshing: coordinator.store.isRefreshingSources,
                        palette: palette,
                        onRefresh: { Task { await refreshSingleSource(source.id) } },
                        onToggleFolder: { folderID in Task { await toggleSource(source.id, inFolder: folderID) } },
                        onRemove: { pendingRemovalSource = source }
                    )
                }
            }
        } header: {
            Text("Registered Sources", comment: "Section header listing registered Store sources.")
        }
    }

    private func syncEngineFromStoreState() async {
        let engineSources = await coordinator.catalogEngine.allRegisteredSources()
        if !engineSources.isEmpty {
            coordinator.store.registeredSources = engineSources
        } else {
            for source in coordinator.store.registeredSources {
                _ = try? await coordinator.catalogEngine.registerSource(id: source.id, feedURL: source.feedURL, displayName: source.displayName)
            }
        }
        if !coordinator.store.hasModifiedFoldersLocally {
            let engineFolders = await coordinator.catalogEngine.allFolders()
            if !engineFolders.isEmpty { coordinator.store.sourceFolders = engineFolders }
        }
        for feed in await coordinator.catalogEngine.allFeeds() { coordinator.store.feedsBySourceID[feed.id] = feed }
    }

    private func addValidatedSource() async {
        validationMessage = nil
        let raw = sourceURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw) else {
            validationMessage = .localized(
                LocalizedStringResource("Enter a valid HTTPS URL.", comment: "Validation error when URL syntax is invalid.")
            )
            return
        }
        do {
            let validated = try EndpointValidator.validateExternalHTTPS(url)
            let digestPrefix = VelaDigestHelper.sha256Hex(validated.url.absoluteString).prefix(16)
            let sourceID = "\(validated.host)-\(digestPrefix)"
            let descriptor = try await coordinator.catalogEngine.registerSource(
                id: sourceID, feedURL: validated.url, displayName: validated.host
            )
            if !coordinator.store.registeredSources.contains(where: { $0.feedURL == descriptor.feedURL }) {
                coordinator.store.registeredSources.append(descriptor)
            }
            sourceURLInput = ""
            await coordinator.persistStoreCatalogState()
            await refreshSingleSource(descriptor.id)
        } catch let error as VelaError {
            validationMessage = .verbatim(error.userSummary)
        } catch {
            validationMessage = .verbatim(error.localizedDescription)
        }
    }

    private func createFolder(named name: String) async {
        let folder = await coordinator.catalogEngine.createFolder(name: name)
        coordinator.store.sourceFolders.append(folder)
        coordinator.store.hasModifiedFoldersLocally = true
        await coordinator.persistStoreCatalogState()
    }

    private func renameFolder(_ folder: SourceFolder, to rawName: String) async {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = coordinator.store.sourceFolders.firstIndex(where: { $0.id == folder.id }) else { return }
        coordinator.store.sourceFolders[idx].name = trimmed
        coordinator.store.hasModifiedFoldersLocally = true
        await coordinator.persistStoreCatalogState()
    }

    private func deleteFolder(_ folder: SourceFolder) async {
        coordinator.store.sourceFolders.removeAll { $0.id == folder.id }
        if coordinator.store.selectedFolderID == folder.id { coordinator.store.selectedFolderID = nil }
        coordinator.store.hasModifiedFoldersLocally = true
        await coordinator.persistStoreCatalogState()
    }

    private func toggleSource(_ sourceID: String, inFolder folderID: UUID) async {
        guard let idx = coordinator.store.sourceFolders.firstIndex(where: { $0.id == folderID }) else { return }
        if coordinator.store.sourceFolders[idx].sourceIDs.contains(sourceID) {
            coordinator.store.sourceFolders[idx].sourceIDs.removeAll { $0 == sourceID }
        } else {
            await coordinator.catalogEngine.assignSource(sourceID, toFolder: folderID)
            coordinator.store.sourceFolders[idx].sourceIDs.append(sourceID)
        }
        coordinator.store.hasModifiedFoldersLocally = true
        await coordinator.persistStoreCatalogState()
    }

    private func refreshSingleSource(_ id: String) async {
        coordinator.store.isRefreshingSources = true
        defer { coordinator.store.isRefreshingSources = false }
        let outcome = await coordinator.catalogEngine.refreshSource(id: id)
        if case .success(let feed) = outcome {
            coordinator.store.feedsBySourceID[id] = feed
            if let index = coordinator.store.registeredSources.firstIndex(where: { $0.id == id }) {
                coordinator.store.registeredSources[index].displayName = feed.name
            }
            await coordinator.persistStoreCatalogState()
        } else if case .failure(let err) = outcome {
            let name = coordinator.store.registeredSources.first(where: { $0.id == id })?.displayName ?? id
            coordinator.store.lastBatchRefreshResult = SourceBatchRefreshResult(
                updatedSourceIDs: [],
                failedSources: [SourceFailureRecord(sourceID: id, sourceName: name, error: err)]
            )
        }
        await coordinator.recomputeSourceUpdates()
    }

    private func refreshAllSources() async {
        coordinator.store.isRefreshingSources = true
        defer { coordinator.store.isRefreshingSources = false }
        await applyBatchResult(await coordinator.catalogEngine.refreshBatch())
    }

    private func retryFailedSources(from previous: SourceBatchRefreshResult) async {
        coordinator.store.isRefreshingSources = true
        defer { coordinator.store.isRefreshingSources = false }
        let retried = await coordinator.catalogEngine.retryFailed(from: previous)
        let merged = SourceBatchRefreshResult(
            updatedSourceIDs: Array(Set(previous.updatedSourceIDs + retried.updatedSourceIDs)).sorted(),
            failedSources: retried.failedSources
        )
        await applyBatchResult(merged)
    }

    private func applyBatchResult(_ result: SourceBatchRefreshResult) async {
        coordinator.store.lastBatchRefreshResult = result
        for feed in await coordinator.catalogEngine.allFeeds() {
            coordinator.store.feedsBySourceID[feed.id] = feed
        }
        await coordinator.recomputeSourceUpdates()
    }

    private func removeSource(_ source: RegisteredSourceDescriptor) async {
        await coordinator.catalogEngine.removeSource(id: source.id)
        coordinator.store.registeredSources.removeAll { $0.id == source.id }
        coordinator.store.feedsBySourceID.removeValue(forKey: source.id)
        for idx in coordinator.store.sourceFolders.indices {
            coordinator.store.sourceFolders[idx].sourceIDs.removeAll { $0 == source.id }
        }
        await coordinator.persistStoreCatalogState()
        await coordinator.recomputeSourceUpdates()
    }
}
