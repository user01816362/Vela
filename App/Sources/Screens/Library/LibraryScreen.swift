import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem

struct LibraryScreen: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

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
                    usesSplitSelection: usesSplitSelection,
                    preferInspectorForHelp: horizontalSizeClass != .compact,
                    onRequestRemove: { recordPendingRemoval = $0 }
                )
            }
        }
        .navigationTitle("Library")
        .velaNavigationBarMinimization()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if coordinator.activity.activeWorkCount > 0 {
                    Button {
                        coordinator.router.activeSheet = .activity(selectedJobID: nil)
                    } label: {
                        LibraryActivityToolbarLabel(activeCount: coordinator.activity.activeWorkCount)
                    }
                    .accessibilityLabel("Activity, \(coordinator.activity.activeWorkCount) active")
                }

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

                Button {
                    coordinator.router.activeSheet = .accountAndSettings(initialSection: nil)
                } label: {
                    Label("Account", systemImage: "person.crop.circle")
                }
            }
        }
        .fileImporter(
            isPresented: $isImportingIPA,
            allowedContentTypes: Self.importableIPATypes
        ) { result in
            switch result {
            case .success(let url):
                Task {
                    await coordinator.importLocalIPA(from: url)
                }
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
    let usesSplitSelection: Bool
    let preferInspectorForHelp: Bool
    let onRequestRemove: @MainActor (AppRecord) -> Void

    var body: some View {
        @Bindable var library = coordinator.library
        let summary = coordinator.activity.capacitySummary
        let showSlotAlert = summary.remainingKnownSlots == 0
            || library.occupiedDeviceSlotCount >= summary.maxSlots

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

            if showSlotAlert {
                Section {
                    LibrarySlotNoticeRow(
                        occupiedCount: library.occupiedDeviceSlotCount,
                        maxSlots: summary.maxSlots,
                        statusLine: summary.capacityStatusLine
                    ) {
                        coordinator.router.open(.fullCapacity(forJobID: nil))
                    }
                }
            }

            if library.availableFilters.count > 1 {
                Section {
                    LibraryFilterStrip(
                        availableFilters: library.availableFilters,
                        selectedFilter: $library.selectedFilter
                    )
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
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
                        .buttonStyle(.bordered)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(library.visibleRecords) { record in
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

                        LibraryAppRow(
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
                            onPrimaryAction: { action in
                                handleRowAction(action, record: record, activeJob: job)
                            },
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
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $library.searchText, prompt: Text("Search apps"))
        .refreshable {
            await coordinator.syncObservedCapacityState()
            await coordinator.recomputeSourceUpdates()
            coordinator.refreshLibraryBanner()
        }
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
