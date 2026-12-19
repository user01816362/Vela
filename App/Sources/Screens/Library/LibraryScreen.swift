import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem

struct LibraryScreen: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var isImportingIPA = false
    @State private var recordPendingRemoval: AppRecord?

    let coordinator: VelaAppCoordinator
    let usesSplitSelection: Bool

    init(coordinator: VelaAppCoordinator, usesSplitSelection: Bool = false) {
        self.coordinator = coordinator
        self.usesSplitSelection = usesSplitSelection
    }

    var body: some View {
        let library = coordinator.library
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        Group {
            if library.records.isEmpty {
                LibraryFirstLaunchEmptyState(
                    onImportIPA: { isImportingIPA = true },
                    onBrowseStore: { coordinator.router.selectedDestination = .store },
                    onRestoreBackup: {
                        coordinator.router.open(.settings(section: SettingsSectionKind.backups.rawValue))
                    }
                )
            } else {
                LibraryPopulatedList(
                    coordinator: coordinator,
                    palette: palette,
                    usesSplitSelection: usesSplitSelection,
                    preferInspectorForHelp: horizontalSizeClass != .compact,
                    onRequestRemove: { recordPendingRemoval = $0 }
                )
            }
        }
        .navigationTitle("Library")
        .velaNavigationBarMinimization()
        .toolbar {
            if coordinator.activity.activeWorkCount > 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        coordinator.router.activeSheet = .activity(selectedJobID: nil)
                    } label: {
                        LibraryActivityToolbarLabel(activeCount: coordinator.activity.activeWorkCount)
                    }
                    .accessibilityLabel("Activity, \(coordinator.activity.activeWorkCount) active")
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Import IPA from Files…", systemImage: "doc.badge.plus") {
                        isImportingIPA = true
                    }
                    Button("Download from HTTPS URL", systemImage: "link.badge.plus") {
                        coordinator.router.presentSheet(.httpsImport, preservingCurrent: false)
                    }
                } label: {
                    Label("Import IPA", systemImage: "plus")
                }
            }

            ToolbarSpacer(.fixed, placement: .topBarTrailing)

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    coordinator.router.activeSheet = .accountAndSettings(initialSection: nil)
                } label: {
                    LibraryAccountAvatarButton(palette: palette)
                }
                .accessibilityLabel("Account")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .fileImporter(
            isPresented: $isImportingIPA,
            allowedContentTypes: Self.importableIPATypes
        ) { result in
            switch result {
            case .success(let url):
                Task { await coordinator.importLocalIPA(from: url) }
            case .failure(let error):
                coordinator.activity.lastError = VelaError(
                    category: .archiveUnsafe,
                    stage: "file_picker",
                    userSummary: "Vela could not open the selected file.",
                    correctiveAction: "Try selecting the IPA file again from Files.",
                    technicalCode: error.localizedDescription,
                    isRetryable: true
                )
            }
        }
        .confirmationDialog(
            "Remove app from Vela?",
            item: $recordPendingRemoval,
            titleVisibility: .visible
        ) { record in
            Button("Remove \(record.displayName)", role: .destructive) {
                coordinator.library.removeRecord(id: record.id)
                coordinator.refreshLibraryBanner()
            }
            Button("Cancel", role: .cancel) {}
        } message: { record in
            if record.copyKind == .installedOnDevice {
                Text("Removing this record from Vela does not uninstall \(record.displayName) from your Home Screen. Its active device slot remains occupied until removed from the device.")
            } else {
                Text("Removes \(record.displayName) from your Vela Library.")
            }
        }
    }

    private static var importableIPATypes: [UTType] {
        let ipaType = UTType("com.apple.itunes.ipa")
            ?? UTType(filenameExtension: "ipa")
            ?? .zip
        return [ipaType, .zip]
    }
}

private struct LibraryPopulatedList: View {
    let coordinator: VelaAppCoordinator
    let palette: VelaPalette
    let usesSplitSelection: Bool
    let preferInspectorForHelp: Bool
    let onRequestRemove: @MainActor (AppRecord) -> Void

    var body: some View {
        @Bindable var library = coordinator.library
        let summary = coordinator.activity.capacitySummary
        let showSlotCard = library.occupiedDeviceSlotCount > 0
            || summary.remainingKnownSlots == 0
            || library.occupiedDeviceSlotCount >= summary.maxSlots
        let isGroupedAll = library.selectedFilter == .all
            && library.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        List {
            LibraryTopBannerSection(
                banner: library.consequentialBanner,
                removedTaskMessage: coordinator.router.removedTaskBannerMessage,
                lastError: coordinator.activity.lastError,
                onOpenBannerTarget: { target in
                    coordinator.router.open(target, preferInspector: preferInspectorForHelp)
                },
                onDismissRemovedTask: { coordinator.router.removedTaskBannerMessage = nil },
                onDismissError: { coordinator.activity.lastError = nil }
            )

            if showSlotCard {
                Section {
                    LibrarySlotNoticeRow(
                        occupiedCount: library.occupiedDeviceSlotCount,
                        maxSlots: summary.maxSlots,
                        statusLine: summary.capacityStatusLine
                    ) {
                        coordinator.router.open(.fullCapacity(forJobID: nil))
                    }
                    .listRowBackground(palette.groupedSurface)
                }
            }

            if library.availableFilters.count > 1 {
                Section {
                    LibraryFilterStrip(
                        availableFilters: library.availableFilters,
                        selectedFilter: $library.selectedFilter
                    )
                    .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

            if library.visibleRecords.isEmpty {
                Section {
                    VelaEmptyStateView(
                        "No matching apps",
                        systemImage: "magnifyingglass",
                        description: "Try a different search term or reset your active filter."
                    ) {
                        Button("Clear Filters") {
                            library.searchText = ""
                            library.selectedFilter = .all
                        }
                        .buttonStyle(.glass)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else if isGroupedAll {
                groupedRecordSections(records: library.visibleRecords)
            } else {
                Section {
                    ForEach(library.visibleRecords) { record in
                        appRow(for: record)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.groupedBackground)
        .velaScrollEdgeFade()
        .navigationSubtitle(subtitleText(recordsCount: library.records.count, occupied: library.occupiedDeviceSlotCount, maxSlots: summary.maxSlots))
        .searchable(text: $library.searchText, prompt: Text("Search apps"))
        .refreshable {
            await coordinator.syncObservedCapacityState()
            await coordinator.recomputeSourceUpdates()
            coordinator.refreshLibraryBanner()
        }
    }

    private func subtitleText(recordsCount: Int, occupied: Int, maxSlots: Int) -> Text {
        if occupied > 0 {
            return Text(
                "\(occupied) of \(maxSlots) device slots active",
                comment: "Navigation bar subtitle showing occupied and total device app slots."
            )
        }
        return Text(
            "\(recordsCount) in Library",
            comment: "Navigation bar subtitle showing the total number of apps in Library."
        )
    }

    @ViewBuilder
    private func groupedRecordSections(records: [AppRecord]) -> some View {
        let onDevice = records.filter { $0.copyKind == .installedOnDevice }
        let inVela = records.filter { $0.copyKind == .guestInVela }
        let savedAndSigned = records.filter {
            $0.copyKind == .savedFile || $0.copyKind == .signedOutput || $0.copyKind == .inactiveBackup
        }

        if !onDevice.isEmpty {
            Section("On Device") {
                ForEach(onDevice) { appRow(for: $0) }
            }
        }
        if !inVela.isEmpty {
            Section("In Vela") {
                ForEach(inVela) { appRow(for: $0) }
            }
        }
        if !savedAndSigned.isEmpty {
            Section {
                ForEach(savedAndSigned) { appRow(for: $0) }
            } header: {
                Text("Saved & Signed", comment: "Library section header for local IPA files, signed archives, and backups.")
            }
        }
    }

    private func appRow(for record: AppRecord) -> some View {
        let library = coordinator.library
        let job = coordinator.activity.activeJob(forAppID: record.id)
            ?? coordinator.activity.jobs.first(where: {
                $0.appID == record.id && $0.stage == .restoreIncomplete
            })
        let progressState = job.map { activeJob in
            VelaProgressState.transfer(
                receivedBytes: activeJob.progress.bytesCompleted,
                totalBytes: activeJob.progress.totalBytes
            )
        }
        let iconImage = AppIconCache.shared.image(
            forRelativePath: record.iconRelativePath,
            rootDirectory: coordinator.fileStore.rootDirectory
        )

        return LibraryAppRow(
            appID: record.id,
            displayName: record.displayName,
            copyKind: record.copyKind,
            versionDisplay: record.version.formattedDisplayVersion,
            effectiveExpiryDate: record.effectiveExpiryDate,
            iconImage: iconImage,
            iconAccentHex: record.iconAccentHex,
            activeContainerName: library.activeContainerNameByAppID[record.id],
            hasUpdateAvailable: library.updateAvailableAppIDs.contains(record.id),
            activeJobStage: job?.stage,
            activeJobProgress: progressState,
            isHostApp: record.isHostApp,
            isHiddenApp: record.isHidden,
            onOpenDetail: { openDetail(for: record.id) },
            onPrimaryAction: { action in handleRowAction(action, record: record, activeJob: job) },
            onAskHelp: {
                coordinator.openContextualHelp(
                    appID: record.id,
                    jobID: job?.id,
                    preferInspector: preferInspectorForHelp
                )
            },
            onToggleHidden: {
                Task { await coordinator.toggleHiddenState(for: record.id) }
            },
            onRequestRemove: { onRequestRemove(record) }
        )
        .listRowBackground(palette.groupedSurface)
    }

    private func openDetail(for appID: UUID) {
        if usesSplitSelection {
            coordinator.router.selectedSplitSubject = .library(appID: appID)
        } else {
            coordinator.router.open(.libraryApp(appID: appID))
        }
    }

    private func handleRowAction(
        _ action: LibraryRowActionID,
        record: AppRecord,
        activeJob: JobRecord?
    ) {
        switch action {
        case .cancel:
            guard let job = activeJob, job.isCancellable else { return }
            coordinator.activity.upsertJob(job.transitioning(to: .cancelled))
            Task {
                _ = await coordinator.capacityPlanner.releaseReservation(for: job.id)
                coordinator.activity.capacitySummary = await coordinator.capacityPlanner.currentSummary()
            }
        case .checkStatus, .retryRestore:
            if let job = activeJob {
                coordinator.router.open(.job(jobID: job.id, accountScope: job.accountID))
            } else {
                openDetail(for: record.id)
            }
        case .refresh:
            coordinator.router.open(.settings(section: SettingsSectionKind.refreshSchedule.rawValue))
        case .open, .run, .review, .restore:
            openDetail(for: record.id)
        }
    }
}
