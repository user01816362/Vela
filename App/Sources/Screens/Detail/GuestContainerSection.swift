import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem
import VelaGuests
import VelaStore

struct GuestContainerSection: View {
    @State private var containers: [GuestContainer] = []
    @State private var activeContainerID: UUID? = nil
    @State private var missingFolderAlert: MissingFolderNotice? = nil
    @State private var externalAccessibilityByID: [UUID: Bool] = [:]
    @State private var credentialCapacity: CredentialCapacitySnapshot? = nil
    @State private var installedVersions: [GuestInstalledVersion] = []
    @State private var activeVersionRules: [VersionSuppressionRule] = []
    @State private var crashState: GuestCrashState? = nil
    @State private var pendingConfirmation: GuestPendingConfirmation? = nil
    @State private var isCreatingContainer: Bool = false
    @State private var newContainerName: String = ""
    @State private var renamingContainer: GuestContainer? = nil
    @State private var renameContainerName: String = ""
    @State private var isPickingFolder: Bool = false
    @State private var reconnectingContainerID: UUID? = nil
    @State private var statusFeedback: GuestStatusFeedback? = nil

    let coordinator: VelaAppCoordinator
    let appID: UUID
    let bundleIdentifier: String
    let sourceID: String
    let releaseChannel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let missingFolderAlert {
                GuestMissingFolderCard(
                    notice: missingFolderAlert,
                    hasAlternateContainer: containers.contains { $0.id != missingFolderAlert.containerID },
                    onReconnectFolder: {
                        reconnectingContainerID = missingFolderAlert.containerID
                        isPickingFolder = true
                    },
                    onChooseAnother: {
                        if let alternate = containers.first(where: { $0.id != missingFolderAlert.containerID }) {
                            selectContainer(alternate.id)
                        } else {
                            newContainerName = ""
                            isCreatingContainer = true
                        }
                    }
                )
            }

            if let crashState, crashState.isCrashLoopGuarded {
                GuestCrashRecoveryCard(
                    crashState: crashState,
                    previousVersion: installedVersions.first { !$0.isActiveVersion },
                    onStartNewData: { newContainerName = ""; isCreatingContainer = true },
                    onRestorePreviousVersion: { activateVersion($0) },
                    onViewDiagnostics: { coordinator.buildSupportReport(for: nil) }
                )
            }

            containersCard

            GuestVersionHistoryCard(
                versions: installedVersions,
                activeRules: activeVersionRules,
                onActivateVersion: { activateVersion($0) },
                onSkipBuild: { skipBuild($0) },
                onPauseThrough: { pauseThrough($0) },
                onResumeUpdates: { resumeUpdates() },
                onRequestDeleteVersion: { pendingConfirmation = .deleteVersion($0) }
            )
        }
        .task(id: appID) { await reloadGuestState() }
        .alert("New Data Container", isPresented: $isCreatingContainer) {
            TextField("Name (for example, Work)", text: $newContainerName)
            Button("Create") { createLocalContainer() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Creates a separate on-device data set for this app without changing your current default.")
        }
        .alert("Rename Data Container", item: $renamingContainer) { container in
            TextField("Container name", text: $renameContainerName)
            Button("Rename") { renameContainer(container.id) }
            Button("Cancel", role: .cancel) {}
        } message: { container in
            Text("Choose a new name for \(container.name). Saved app data and its internal identifier stay unchanged.", comment: "Alert message explaining that renaming a guest data container preserves data and ID.")
        }
        .fileImporter(isPresented: $isPickingFolder, allowedContentTypes: [.folder]) { handlePickedFolder($0) }
        .confirmationDialog(pendingConfirmation?.dialogTitle ?? "Confirm Data Action", item: $pendingConfirmation, titleVisibility: .visible) { pending in
            switch pending {
            case .containerAction(let impact):
                if !impact.blockedByActiveSession {
                    Button(GuestPendingConfirmation.actionLabel(for: impact.action), role: .destructive) {
                        executeContainerAction(impact.action, on: impact.containerID)
                    }
                }
            case .deleteVersion(let version):
                let isolatedVersion = "\u{2066}\(version.displayVersion)\u{2069}"
                Button("Delete \(isolatedVersion)", role: .destructive) { deleteInstalledVersion(version.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            switch pending {
            case .containerAction(let impact):
                if impact.blockedByActiveSession {
                    Text("\(impact.containerName) is currently open in an active guest session. Close the running session before modifying its data.")
                } else if let replacement = impact.replacementDefaultContainerName {
                    Text("\(impact.summaryText) \(replacement) will become the default data container.")
                } else {
                    Text(verbatim: impact.summaryText)
                }
            case .deleteVersion(let version):
                let isolatedVersion = "\u{2066}\(version.displayVersion)\u{2069}"
                Text("Deletes only the saved binary for \(isolatedVersion). Your data containers remain untouched.")
            }
        }
    }

    private var containersCard: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Data Containers").font(.headline)
                    Spacer()
                    Menu("Add Data Set", systemImage: "plus") {
                        Button("New On-Device Data Set", systemImage: "folder.badge.plus") {
                            newContainerName = ""
                            isCreatingContainer = true
                        }
                        Button("Link External Folder", systemImage: "link") {
                            reconnectingContainerID = nil
                            isPickingFolder = true
                        }
                    }
                    .font(.footnote.weight(.medium))
                }

                ForEach(containers) { container in
                    GuestContainerRow(
                        container: container,
                        isActive: container.id == activeContainerID,
                        externalFolderAccessible: externalAccessibilityByID[container.id],
                        recommendedRemoval: container.storageLocation.isExternal ? .detach : .deleteContainer,
                        onSelectActive: { selectContainer(container.id) },
                        onMakeDefault: { makeDefault(container.id) },
                        onRequestRename: {
                            renameContainerName = container.name
                            renamingContainer = container
                        },
                        onReconnectFolder: reconnectHandler(for: container),
                        onRequestAction: { previewContainerAction($0, on: container.id) }
                    )
                    if container.id != containers.last?.id { Divider() }
                }

                if let credentialCapacity {
                    Divider()
                    GuestCredentialCapacityFooter(snapshot: credentialCapacity)
                }

                if let statusFeedback {
                    Group {
                        switch statusFeedback {
                        case .localized(let resource): Text(resource)
                        case .verbatim(let text): Text(verbatim: text)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func reloadGuestState() async {
        _ = await coordinator.guestContainers.ensureDefaultContainer(for: appID)
        let list = await coordinator.guestContainers.containers(for: appID)
        let active = await coordinator.guestContainers.activeSelection(for: appID)
            ?? list.first(where: \.isDefault)
            ?? list.first

        containers = list
        activeContainerID = active?.id
        coordinator.library.containersByAppID[appID] = list

        var accessMap: [UUID: Bool] = [:]
        var activeMissingNotice: MissingFolderNotice?
        for container in list where container.storageLocation.isExternal {
            let resolution = await coordinator.guestContainers.resolveForLaunch(containerID: container.id)
            switch resolution {
            case .ready:
                accessMap[container.id] = true
            case .missingLocation(let id, let name, let provider, _, _):
                accessMap[container.id] = false
                if container.id == active?.id {
                    activeMissingNotice = MissingFolderNotice(containerID: id, containerName: name, providerLabel: provider)
                }
            case .deletedOrUnknown:
                accessMap[container.id] = false
            }
        }
        externalAccessibilityByID = accessMap
        missingFolderAlert = activeMissingNotice
        credentialCapacity = await coordinator.credentialAllocator.capacitySnapshot()

        if let active {
            coordinator.library.activeContainerNameByAppID[appID] = active.name
            crashState = await coordinator.guestLauncher.crashTracker.state(for: appID, containerID: active.id)
        }

        installedVersions = await coordinator.guestVersions.versions(for: appID)
        let scope = VersionScopeKey(bundleIdentifier: bundleIdentifier, sourceID: sourceID, releaseChannel: releaseChannel)
        activeVersionRules = await coordinator.versionDecisions.activeRules(for: scope)
    }

    private func reconnectHandler(for container: GuestContainer) -> (@MainActor () -> Void)? {
        guard container.storageLocation.isExternal else { return nil }
        return {
            reconnectingContainerID = container.id
            isPickingFolder = true
        }
    }

    private func selectContainer(_ id: UUID) {
        runGuestMutation { _ = try await coordinator.guestContainers.setActiveSelection(containerID: id, for: appID) }
    }

    private func makeDefault(_ id: UUID) {
        runGuestMutation { _ = try await coordinator.guestContainers.setDefaultContainer(id: id) }
    }

    private func createLocalContainer() {
        let name = newContainerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        runGuestMutation { _ = try await coordinator.guestContainers.createContainer(for: appID, name: name) }
    }

    private func renameContainer(_ id: UUID) {
        let trimmed = renameContainerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        runGuestMutation {
            let renamed = try await coordinator.guestContainers.renameContainer(id: id, to: trimmed)
            statusFeedback = .localized(LocalizedStringResource("Renamed container to \(renamed.name).", comment: "Feedback after renaming a guest data container."))
        }
    }

    private func handlePickedFolder(_ result: Result<URL, any Error>) {
        guard case .success(let url) = result else { reconnectingContainerID = nil; return }
        let targetReconnectID = reconnectingContainerID
        reconnectingContainerID = nil
        let captured = GuestFolderBookmarkHelper.createBookmark(for: url)
        let location = ContainerStorageLocation.externalLinkedFolder(bookmarkHash: captured.bookmarkHash, displayProvider: captured.folderName)

        runGuestMutation {
            try await coordinator.fileStore.saveRawData(captured.bookmarkData, to: "Guests/Bookmarks/\(captured.bookmarkHash).bookmark")
            if let existingID = targetReconnectID {
                let updated = try await coordinator.guestContainers.reconnectExternalFolder(containerID: existingID, storageLocation: location)
                missingFolderAlert = nil
                statusFeedback = .localized("Reconnected \(updated.name) to \(captured.folderName).")
            } else {
                _ = try await coordinator.guestContainers.createContainer(for: appID, name: captured.folderName, storageLocation: location)
            }
        }
    }

    private func previewContainerAction(_ action: GuestDataAction, on containerID: UUID) {
        Task {
            do { pendingConfirmation = .containerAction(try await coordinator.guestContainers.previewAction(action, on: containerID)) }
            catch { recordFeedback(for: error) }
        }
    }

    private func executeContainerAction(_ action: GuestDataAction, on containerID: UUID) {
        runGuestMutation { statusFeedback = .verbatim(try await coordinator.guestContainers.executeAction(action, on: containerID).summary) }
    }

    private func activateVersion(_ version: GuestInstalledVersion) {
        runGuestMutation {
            if let activeID = activeContainerID,
               let currentActive = installedVersions.first(where: \.isActiveVersion),
               currentActive.id != version.id {
                let sourceDir: URL? = if let activeContainer = containers.first(where: { $0.id == activeID }),
                                         case .onThisDevice(let relPath) = activeContainer.storageLocation {
                    coordinator.fileStore.rootDirectory.appendingPathComponent(relPath, isDirectory: true)
                } else {
                    nil
                }
                _ = try await coordinator.guestVersions.prepareDowngrade(
                    appID: appID, containerID: activeID, toVersionID: version.id,
                    currentDataBytes: 0, sourceContainerDirectory: sourceDir
                )
            }
            _ = try await coordinator.guestVersions.activateVersion(id: version.id, for: appID)
            let isolatedVersion = "\u{2066}\(version.displayVersion)\u{2069}"
            statusFeedback = .localized("Switched active version to \(isolatedVersion) with a saved data checkpoint.")
        }
    }

    private func deleteInstalledVersion(_ id: UUID) {
        runGuestMutation {
            let report = try await coordinator.guestVersions.deleteVersion(id: id)
            let isolatedVersion = "\u{2066}\(report.versionDisplay)\u{2069}"
            statusFeedback = .localized("Deleted \(isolatedVersion). Data containers were kept.")
        }
    }

    private func skipBuild(_ version: GuestInstalledVersion) {
        Task {
            await coordinator.versionDecisions.skipBuild(
                bundleID: bundleIdentifier, sourceID: sourceID, channel: releaseChannel,
                buildKey: VersionBuildIdentifier(marketingVersion: version.marketingVersion, buildNumber: version.buildNumber)
            )
            await reloadGuestState()
        }
    }

    private func pauseThrough(_ version: GuestInstalledVersion) {
        Task {
            await coordinator.versionDecisions.pauseThrough(
                bundleID: bundleIdentifier, sourceID: sourceID, channel: releaseChannel,
                versionKey: VersionBuildIdentifier(marketingVersion: version.marketingVersion, buildNumber: version.buildNumber)
            )
            await reloadGuestState()
        }
    }

    private func resumeUpdates() {
        Task {
            await coordinator.versionDecisions.resumeUpdates(bundleID: bundleIdentifier, sourceID: sourceID, channel: releaseChannel)
            await reloadGuestState()
        }
    }

    private func runGuestMutation(_ operation: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await operation(); await reloadGuestState() }
            catch { recordFeedback(for: error) }
        }
    }

    private func recordFeedback(for error: Error) {
        statusFeedback = .verbatim((error as? VelaError)?.userSummary ?? error.localizedDescription)
    }
}
