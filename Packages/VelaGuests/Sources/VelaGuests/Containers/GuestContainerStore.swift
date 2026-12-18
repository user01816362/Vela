import Foundation
import VelaCore

/// Actor managing named data containers per guest app with immutable UUID routing,
/// human-readable default naming (`"Personal"`), explicit missing-folder prompts without
/// silent fallback, default replacement preview, and active-session mutation locking.
public actor GuestContainerStore {
    public static let defaultInitialContainerName = "Personal"

    private var containersByID: [UUID: GuestContainer] = [:]
    private var activeSelectionByApp: [UUID: UUID] = [:]
    private var accessibilityChecker: any ExternalFolderAccessibilityChecker
    private let fileStore: AtomicFileStore?
    private let persistencePath: String

    public init(
        accessibilityChecker: any ExternalFolderAccessibilityChecker = DefaultExternalFolderAccessibilityChecker(),
        fileStore: AtomicFileStore? = nil,
        persistencePath: String = "Guests/containers.json"
    ) {
        self.accessibilityChecker = accessibilityChecker
        self.fileStore = fileStore
        self.persistencePath = persistencePath
    }

    public func setAccessibilityChecker(_ checker: any ExternalFolderAccessibilityChecker) {
        self.accessibilityChecker = checker
    }

    public func loadPersisted() async {
        guard let fileStore else { return }
        if let loaded = try? await fileStore.load(PersistedGuestContainerSnapshot.self, from: persistencePath, quarantineIfCorrupt: false),
           let snapshot = loaded.value {
            containersByID = Dictionary(snapshot.containers.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            activeSelectionByApp = snapshot.restoredActiveSelections(validContainerIDs: Set(containersByID.keys))
            return
        }
        if let legacy = try? await fileStore.load([GuestContainer].self, from: persistencePath), let items = legacy.value {
            containersByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            activeSelectionByApp = [:]
            for container in containersByID.values where container.isDefault {
                activeSelectionByApp[container.appID] = container.id
            }
        }
    }

    /// Creates or returns the initial human-named default container (`"Personal"` instead of raw UUID).
    @discardableResult
    public func ensureDefaultContainer(
        for appID: UUID,
        isHiddenApp: Bool = false,
        preferredName: String = defaultInitialContainerName,
        now: Date = Date()
    ) async -> GuestContainer {
        if let existingDefault = defaultContainer(for: appID) {
            return existingDefault
        }
        let containerID = UUID()
        let cleanName = sanitizeContainerName(preferredName)
        let container = GuestContainer(
            id: containerID,
            appID: appID,
            name: cleanName,
            storageLocation: .onThisDevice(relativePath: "Guests/\(appID.uuidString)/Containers/\(containerID.uuidString)"),
            isDefault: true,
            credentialGroupID: nil,
            isHiddenApp: isHiddenApp,
            createdAt: now,
            lastUsedAt: now,
            isLockedByActiveSession: false
        )
        containersByID[containerID] = container
        if activeSelectionByApp[appID] == nil {
            activeSelectionByApp[appID] = containerID
        }
        await persist()
        return container
    }

    @discardableResult
    public func createContainer(
        for appID: UUID,
        name: String,
        storageLocation: ContainerStorageLocation? = nil,
        makeDefault: Bool = false,
        isHiddenApp: Bool = false,
        now: Date = Date()
    ) async throws -> GuestContainer {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw VelaError.archiveUnsafe(stage: "container_create", summary: "Container name cannot be empty.", code: "CONTAINER_EMPTY_NAME")
        }

        let containerID = UUID()
        let location = storageLocation ?? .onThisDevice(
            relativePath: "Guests/\(appID.uuidString)/Containers/\(containerID.uuidString)"
        )
        let existing = containers(for: appID)
        let shouldBeDefault = makeDefault || existing.isEmpty

        if shouldBeDefault {
            for item in existing where item.isDefault {
                containersByID[item.id]?.isDefault = false
            }
        }

        let container = GuestContainer(
            id: containerID,
            appID: appID,
            name: trimmed,
            storageLocation: location,
            isDefault: shouldBeDefault,
            credentialGroupID: nil,
            isHiddenApp: isHiddenApp,
            createdAt: now,
            lastUsedAt: now,
            isLockedByActiveSession: false
        )
        containersByID[containerID] = container
        if activeSelectionByApp[appID] == nil {
            activeSelectionByApp[appID] = containerID
        }
        await persist()
        return container
    }

    /// Renames a container while preserving its immutable `UUID` routing key.
    @discardableResult
    public func renameContainer(id: UUID, to newName: String) async throws -> GuestContainer {
        guard var container = containersByID[id] else {
            throw missingContainerError(id: id, stage: "container_rename")
        }
        guard !container.isLockedByActiveSession else {
            throw activeSessionLockedError(containerName: container.name, stage: "container_rename")
        }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw VelaError.archiveUnsafe(stage: "container_rename", summary: "Container name cannot be empty.", code: "CONTAINER_EMPTY_NAME")
        }
        container.name = trimmed
        containersByID[id] = container
        await persist()
        return container
    }

    /// Updates a container's storage location (for example, reconnecting a revoked external folder bookmark).
    @discardableResult
    public func reconnectExternalFolder(
        containerID: UUID,
        storageLocation: ContainerStorageLocation
    ) async throws -> GuestContainer {
        guard var container = containersByID[containerID] else {
            throw missingContainerError(id: containerID, stage: "container_reconnect")
        }
        guard !container.isLockedByActiveSession else {
            throw activeSessionLockedError(containerName: container.name, stage: "container_reconnect")
        }
        container.storageLocation = storageLocation
        containersByID[containerID] = container
        await persist()
        return container
    }

    @discardableResult
    public func setActiveSelection(containerID: UUID, for appID: UUID) async throws -> GuestContainer {
        guard let container = containersByID[containerID], container.appID == appID else {
            throw missingContainerError(id: containerID, stage: "container_select")
        }
        activeSelectionByApp[appID] = containerID
        await persist()
        return container
    }

    /// Changes the default container for an app while preserving an active non-default selection.
    @discardableResult
    public func setDefaultContainer(id: UUID) async throws -> GuestContainer {
        guard let target = containersByID[id] else {
            throw missingContainerError(id: id, stage: "container_set_default")
        }
        for item in containers(for: target.appID) {
            containersByID[item.id]?.isDefault = (item.id == id)
        }
        await persist()
        return containersByID[id] ?? target
    }

    public func assignCredentialGroup(_ groupID: Int?, to containerID: UUID) async {
        guard containersByID[containerID] != nil else { return }
        containersByID[containerID]?.credentialGroupID = groupID
        await persist()
    }

    public func setSessionLock(_ locked: Bool, for containerID: UUID, usedAt: Date? = nil) async {
        guard containersByID[containerID] != nil else { return }
        containersByID[containerID]?.isLockedByActiveSession = locked
        if let usedAt {
            containersByID[containerID]?.lastUsedAt = usedAt
        }
        await persist()
    }

    /// Resolves a container strictly by immutable `UUID` before launch.
    /// Revoked/unavailable external folders return `.missingLocation` (never silently falling back to Personal).
    /// Deleted/unknown UUIDs return `.deletedOrUnknown` (opening no guest).
    public func resolveForLaunch(containerID: UUID) async -> ContainerResolutionResult {
        guard let container = containersByID[containerID] else {
            return .deletedOrUnknown(requestedID: containerID)
        }
        if case .externalLinkedFolder(let bookmarkHash, let displayProvider) = container.storageLocation {
            let accessible = await accessibilityChecker.isExternalFolderAccessible(bookmarkHash: bookmarkHash)
            if !accessible {
                return .missingLocation(
                    containerID: container.id,
                    containerName: container.name,
                    providerLabel: displayProvider,
                    canReconnect: true,
                    canChooseAnother: true
                )
            }
        }
        return .ready(container)
    }

    /// Defaults external linked folders to `.detach`, and local device containers to `.deleteContainer`.
    public func recommendedRemovalAction(for containerID: UUID) -> GuestDataAction {
        guard let container = containersByID[containerID] else { return .detach }
        return container.storageLocation.isExternal ? .detach : .deleteContainer
    }

    /// Produces an explicit `ImpactSummary` before any data action, previewing any replacement default.
    public func previewAction(_ action: GuestDataAction, on containerID: UUID) throws -> ImpactSummary {
        guard let container = containersByID[containerID] else {
            throw missingContainerError(id: containerID, stage: "container_preview")
        }
        let replacement = (action == .detach || action == .deleteContainer) && container.isDefault
            ? replacementDefaultCandidate(excluding: containerID, for: container.appID)
            : nil
        return GuestContainerImpactBuilder.build(
            action: action,
            container: container,
            replacementDefault: replacement,
            recommendedAction: recommendedRemovalAction(for: containerID)
        )
    }

    /// Executes a container data mutation. Strictly blocks mutations while `isLockedByActiveSession == true`.
    public func executeAction(_ action: GuestDataAction, on containerID: UUID) async throws -> GuestDataMutationOutcome {
        guard let container = containersByID[containerID] else {
            throw missingContainerError(id: containerID, stage: "container_mutate")
        }
        guard !container.isLockedByActiveSession else {
            throw activeSessionLockedError(containerName: container.name, stage: "container_mutate")
        }

        let summary = try previewAction(action, on: containerID)
        switch action {
        case .detach, .deleteContainer:
            containersByID.removeValue(forKey: containerID)
            let replacementID = summary.replacementDefaultContainerID
            if let replacementID {
                containersByID[replacementID]?.isDefault = true
            }
            if activeSelectionByApp[container.appID] == containerID {
                activeSelectionByApp[container.appID] = replacementID ?? containers(for: container.appID).first?.id
            }
            await persist()
            return GuestDataMutationOutcome(
                action: action,
                containerID: containerID,
                replacementDefaultID: replacementID,
                clearedDocuments: summary.removesDocuments,
                clearedSavedSignIns: summary.clearsSavedSignIns,
                preservedExternalFolder: container.storageLocation.isExternal,
                requiresCredentialClearanceBeforeGroupRelease: container.credentialGroupID != nil,
                summary: summary.summaryText
            )

        case .resetAppData:
            await persist()
            return GuestDataMutationOutcome(
                action: .resetAppData, containerID: containerID, replacementDefaultID: nil,
                clearedDocuments: true, clearedSavedSignIns: false, preservedExternalFolder: true,
                requiresCredentialClearanceBeforeGroupRelease: false, summary: summary.summaryText
            )

        case .clearSavedSignIns:
            await persist()
            return GuestDataMutationOutcome(
                action: .clearSavedSignIns, containerID: containerID, replacementDefaultID: nil,
                clearedDocuments: false, clearedSavedSignIns: true, preservedExternalFolder: true,
                requiresCredentialClearanceBeforeGroupRelease: container.credentialGroupID != nil,
                summary: summary.summaryText
            )
        }
    }

    public func container(id: UUID) -> GuestContainer? { containersByID[id] }
    public func containers(for appID: UUID) -> [GuestContainer] {
        containersByID.values.filter { $0.appID == appID }.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault && !rhs.isDefault }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
    public func defaultContainer(for appID: UUID) -> GuestContainer? { containers(for: appID).first(where: \.isDefault) }
    public func activeSelection(for appID: UUID) -> GuestContainer? { activeSelectionByApp[appID].flatMap { containersByID[$0] } }
    public func allContainers() -> [GuestContainer] { containersByID.values.sorted { $0.createdAt < $1.createdAt } }

    private func replacementDefaultCandidate(excluding removedID: UUID, for appID: UUID) -> GuestContainer? {
        containers(for: appID).first { $0.id != removedID }
    }

    private func sanitizeContainerName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultInitialContainerName : trimmed
    }

    private func missingContainerError(id: UUID, stage: String) -> VelaError {
        VelaError.archiveUnsafe(stage: stage, summary: "Data container \(id.uuidString.prefix(8)) could not be found.", code: "CONTAINER_NOT_FOUND")
    }

    private func activeSessionLockedError(containerName: String, stage: String) -> VelaError {
        VelaError(
            category: .guestIsolationBlocked,
            stage: stage,
            userSummary: "\(containerName) is currently in use by an active guest session.",
            correctiveAction: "Close the running guest session before modifying or removing its data container.",
            technicalCode: "CONTAINER_LOCKED_BY_ACTIVE_SESSION",
            isRetryable: true
        )
    }

    private func persist() async {
        guard let fileStore else { return }
        let snapshot = PersistedGuestContainerSnapshot(
            containers: Array(containersByID.values),
            activeSelectionByApp: activeSelectionByApp
        )
        try? await fileStore.save(snapshot, to: persistencePath)
    }
}
