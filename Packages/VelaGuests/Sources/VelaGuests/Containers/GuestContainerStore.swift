import Foundation
import VelaCore

/// Actor managing named data containers per guest app with immutable UUID routing,
/// human-readable default naming (`"Personal"`), explicit missing-folder prompts without
/// silent fallback, default replacement preview, real disk execution, and active-session locking.
public actor GuestContainerStore {
    public static let defaultInitialContainerName = "Personal"
    public typealias CredentialClearer = @Sendable (String, UUID) async throws -> Void

    private var containersByID: [UUID: GuestContainer] = [:]
    private var activeSelectionByApp: [UUID: UUID] = [:]
    private var accessibilityChecker: any ExternalFolderAccessibilityChecker
    private let fileStore: AtomicFileStore?
    private let persistencePath: String
    private var credentialClearer: CredentialClearer?

    public init(
        accessibilityChecker: (any ExternalFolderAccessibilityChecker)? = nil,
        fileStore: AtomicFileStore? = nil,
        persistencePath: String = "Guests/containers.json",
        credentialClearer: CredentialClearer? = nil
    ) {
        if let accessibilityChecker {
            self.accessibilityChecker = accessibilityChecker
        } else if let rootDirectory = fileStore?.rootDirectory {
            self.accessibilityChecker = FileSystemExternalFolderAccessibilityChecker(rootDirectory: rootDirectory)
        } else {
            self.accessibilityChecker = DefaultExternalFolderAccessibilityChecker()
        }
        self.fileStore = fileStore
        self.persistencePath = persistencePath
        self.credentialClearer = credentialClearer
    }

    public func setAccessibilityChecker(_ checker: any ExternalFolderAccessibilityChecker) { self.accessibilityChecker = checker }
    public func setCredentialClearer(_ clearer: CredentialClearer?) { self.credentialClearer = clearer }

    /// Returns the SafePath-validated local container directory (`rootDirectory/Guests/<safeAppID>/Containers/<containerID>/`).
    public nonisolated func containerDirectoryURL(appID: String, containerID: UUID) -> URL? {
        guard let rootDirectory = fileStore?.rootDirectory, !appID.contains("/"),
              let components = try? SafePath.validatedRelativeComponents(from: appID), components.count == 1 else {
            return nil
        }
        return try? SafePath.resolve(relativePath: "Guests/\(components[0])/Containers/\(containerID.uuidString)", inside: rootDirectory).resolvedURL
    }

    public nonisolated func containerDirectoryURL(appID: UUID, containerID: UUID) -> URL? {
        containerDirectoryURL(appID: appID.uuidString, containerID: containerID)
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
            for container in containersByID.values where container.isDefault { activeSelectionByApp[container.appID] = container.id }
        }
    }

    @discardableResult
    public func ensureDefaultContainer(
        for appID: UUID, isHiddenApp: Bool = false, preferredName: String = defaultInitialContainerName, now: Date = Date()
    ) async -> GuestContainer {
        if let existingDefault = defaultContainer(for: appID) { return existingDefault }
        let containerID = UUID()
        let container = GuestContainer(
            id: containerID, appID: appID, name: sanitizeContainerName(preferredName),
            storageLocation: .onThisDevice(relativePath: "Guests/\(appID.uuidString)/Containers/\(containerID.uuidString)"),
            isDefault: true, credentialGroupID: nil, isHiddenApp: isHiddenApp,
            createdAt: now, lastUsedAt: now, isLockedByActiveSession: false
        )
        try? ensureLocalDirectoryIfNeeded(for: container)
        containersByID[containerID] = container
        if activeSelectionByApp[appID] == nil { activeSelectionByApp[appID] = containerID }
        await persist()
        return container
    }

    @discardableResult
    public func createContainer(
        for appID: UUID, name: String, storageLocation: ContainerStorageLocation? = nil,
        makeDefault: Bool = false, isHiddenApp: Bool = false, now: Date = Date()
    ) async throws -> GuestContainer {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw VelaError.archiveUnsafe(stage: "container_create", summary: "Container name cannot be empty.", code: "CONTAINER_EMPTY_NAME")
        }
        let containerID = UUID()
        let location = storageLocation ?? .onThisDevice(relativePath: "Guests/\(appID.uuidString)/Containers/\(containerID.uuidString)")
        let existing = containers(for: appID)
        let shouldBeDefault = makeDefault || existing.isEmpty
        let container = GuestContainer(
            id: containerID, appID: appID, name: trimmed, storageLocation: location,
            isDefault: shouldBeDefault, credentialGroupID: nil, isHiddenApp: isHiddenApp,
            createdAt: now, lastUsedAt: now, isLockedByActiveSession: false
        )
        try ensureLocalDirectoryIfNeeded(for: container)
        if shouldBeDefault { for item in existing where item.isDefault { containersByID[item.id]?.isDefault = false } }
        containersByID[containerID] = container
        if activeSelectionByApp[appID] == nil { activeSelectionByApp[appID] = containerID }
        await persist()
        return container
    }

    /// Restores a container while preserving its immutable `id: UUID`, refusing to overwrite an
    /// actively session-locked container, creating its local directory on disk, and persisting atomically.
    @discardableResult
    public func restoreContainer(_ container: GuestContainer, makeActive: Bool = false) async throws -> GuestContainer {
        if let existing = containersByID[container.id], existing.isLockedByActiveSession {
            throw activeSessionLockedError(containerName: existing.name, stage: "container_restore")
        }
        if case .onThisDevice(let relativePath) = container.storageLocation {
            _ = try SafePath.validatedRelativeComponents(from: relativePath)
        }
        try ensureLocalDirectoryIfNeeded(for: container)
        let existingForApp = containers(for: container.appID).filter { $0.id != container.id }
        var restored = container
        restored.name = sanitizeContainerName(container.name)
        restored.isLockedByActiveSession = false
        if existingForApp.isEmpty {
            restored.isDefault = true
        } else if restored.isDefault {
            for item in existingForApp where item.isDefault { containersByID[item.id]?.isDefault = false }
        }
        containersByID[restored.id] = restored
        if makeActive || activeSelectionByApp[restored.appID] == nil { activeSelectionByApp[restored.appID] = restored.id }
        await persist()
        return restored
    }

    @discardableResult
    public func renameContainer(id: UUID, to newName: String) async throws -> GuestContainer {
        guard var container = containersByID[id] else { throw missingContainerError(id: id, stage: "container_rename") }
        guard !container.isLockedByActiveSession else { throw activeSessionLockedError(containerName: container.name, stage: "container_rename") }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw VelaError.archiveUnsafe(stage: "container_rename", summary: "Container name cannot be empty.", code: "CONTAINER_EMPTY_NAME")
        }
        container.name = trimmed
        containersByID[id] = container
        await persist()
        return container
    }

    @discardableResult
    public func reconnectExternalFolder(containerID: UUID, storageLocation: ContainerStorageLocation) async throws -> GuestContainer {
        guard var container = containersByID[containerID] else { throw missingContainerError(id: containerID, stage: "container_reconnect") }
        guard !container.isLockedByActiveSession else { throw activeSessionLockedError(containerName: container.name, stage: "container_reconnect") }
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

    @discardableResult
    public func setDefaultContainer(id: UUID) async throws -> GuestContainer {
        guard let target = containersByID[id] else { throw missingContainerError(id: id, stage: "container_set_default") }
        for item in containers(for: target.appID) { containersByID[item.id]?.isDefault = (item.id == id) }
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
        if let usedAt { containersByID[containerID]?.lastUsedAt = usedAt }
        await persist()
    }

    public func resolveForLaunch(containerID: UUID) async -> ContainerResolutionResult {
        guard let container = containersByID[containerID] else { return .deletedOrUnknown(requestedID: containerID) }
        if case .externalLinkedFolder(let bookmarkHash, let displayProvider) = container.storageLocation,
           !(await accessibilityChecker.isExternalFolderAccessible(bookmarkHash: bookmarkHash)) {
            return .missingLocation(
                containerID: container.id, containerName: container.name,
                providerLabel: displayProvider, canReconnect: true, canChooseAnother: true
            )
        }
        return .ready(container)
    }

    public func recommendedRemovalAction(for containerID: UUID) -> GuestDataAction {
        guard let container = containersByID[containerID] else { return .detach }
        return container.storageLocation.isExternal ? .detach : .deleteContainer
    }

    public func previewAction(_ action: GuestDataAction, on containerID: UUID) throws -> ImpactSummary {
        guard let container = containersByID[containerID] else { throw missingContainerError(id: containerID, stage: "container_preview") }
        let replacement = (action == .detach || action == .deleteContainer) && container.isDefault
            ? replacementDefaultCandidate(excluding: containerID, for: container.appID) : nil
        return GuestContainerImpactBuilder.build(
            action: action, container: container,
            replacementDefault: replacement, recommendedAction: recommendedRemovalAction(for: containerID)
        )
    }

    /// Executes a container data mutation and real filesystem/bookmark/credential actions.
    /// Strictly blocks mutations while `isLockedByActiveSession == true` and NEVER deletes external user folders.
    public func executeAction(_ action: GuestDataAction, on containerID: UUID) async throws -> GuestDataMutationOutcome {
        guard let container = containersByID[containerID] else { throw missingContainerError(id: containerID, stage: "container_mutate") }
        guard !container.isLockedByActiveSession else { throw activeSessionLockedError(containerName: container.name, stage: "container_mutate") }
        let summary = try previewAction(action, on: containerID)
        let fm = FileManager.default

        switch action {
        case .detach:
            if case .externalLinkedFolder(let hash, _) = container.storageLocation {
                await removeSavedBookmarkIfUnreferenced(bookmarkHash: hash, excludingContainerID: containerID)
            }
            return await finalizeRemoval(container: container, summary: summary, action: .detach)

        case .deleteContainer:
            if let credentialClearer {
                try await credentialClearer(container.appID.uuidString, container.id)
                guard containersByID[containerID]?.isLockedByActiveSession != true else {
                    throw activeSessionLockedError(containerName: container.name, stage: "container_mutate")
                }
            }
            switch container.storageLocation {
            case .onThisDevice:
                if let dirURL = try localDirectoryURL(for: container), fm.fileExists(atPath: dirURL.path) {
                    try fm.removeItem(at: dirURL)
                }
            case .externalLinkedFolder(let hash, _):
                await removeSavedBookmarkIfUnreferenced(bookmarkHash: hash, excludingContainerID: containerID)
            }
            return await finalizeRemoval(container: container, summary: summary, action: .deleteContainer)

        case .resetAppData:
            if let dirURL = try localDirectoryURL(for: container) {
                if fm.fileExists(atPath: dirURL.path) { try fm.removeItem(at: dirURL) }
                try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            }
            await persist()
            return GuestDataMutationOutcome(
                action: .resetAppData, containerID: containerID, replacementDefaultID: nil,
                clearedDocuments: true, clearedSavedSignIns: false, preservedExternalFolder: true,
                requiresCredentialClearanceBeforeGroupRelease: false, summary: summary.summaryText
            )

        case .clearSavedSignIns:
            if let credentialClearer { try await credentialClearer(container.appID.uuidString, container.id) }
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
    public func defaultContainer(for appID: UUID) -> GuestContainer? { containers(for: appID).first(where: \.isDefault) }
    public func activeSelection(for appID: UUID) -> GuestContainer? { activeSelectionByApp[appID].flatMap { containersByID[$0] } }
    public func allContainers() -> [GuestContainer] { containersByID.values.sorted { $0.createdAt < $1.createdAt } }
    public func containers(for appID: UUID) -> [GuestContainer] {
        containersByID.values.filter { $0.appID == appID }.sorted {
            if $0.isDefault != $1.isDefault { return $0.isDefault && !$1.isDefault }
            return $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id.uuidString < $1.id.uuidString
        }
    }

    private func finalizeRemoval(container: GuestContainer, summary: ImpactSummary, action: GuestDataAction) async -> GuestDataMutationOutcome {
        containersByID.removeValue(forKey: container.id)
        let replacementID = summary.replacementDefaultContainerID
        if let replacementID { containersByID[replacementID]?.isDefault = true }
        if activeSelectionByApp[container.appID] == container.id {
            activeSelectionByApp[container.appID] = replacementID ?? containers(for: container.appID).first?.id
        }
        await persist()
        return GuestDataMutationOutcome(
            action: action, containerID: container.id, replacementDefaultID: replacementID,
            clearedDocuments: summary.removesDocuments, clearedSavedSignIns: summary.clearsSavedSignIns,
            preservedExternalFolder: container.storageLocation.isExternal,
            requiresCredentialClearanceBeforeGroupRelease: container.credentialGroupID != nil,
            summary: summary.summaryText
        )
    }

    private func localDirectoryURL(for container: GuestContainer) throws -> URL? {
        guard let root = fileStore?.rootDirectory, case .onThisDevice(let relPath) = container.storageLocation else { return nil }
        return try SafePath.resolve(relativePath: relPath, inside: root).resolvedURL
    }

    private func ensureLocalDirectoryIfNeeded(for container: GuestContainer) throws {
        if let dirURL = try localDirectoryURL(for: container) { try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true) }
    }

    private func removeSavedBookmarkIfUnreferenced(bookmarkHash: String, excludingContainerID: UUID) async {
        guard let fileStore else { return }
        let stillReferenced = containersByID.values.contains { other in
            guard other.id != excludingContainerID, case .externalLinkedFolder(let hash, _) = other.storageLocation else { return false }
            return hash == bookmarkHash
        }
        guard !stillReferenced,
              let bookmarkPath = FileSystemExternalFolderAccessibilityChecker.bookmarkRelativePath(for: bookmarkHash) else { return }
        _ = await fileStore.removeDisposableFile(at: bookmarkPath, preservedPreviousGoodFile: true)
    }

    private func replacementDefaultCandidate(excluding removedID: UUID, for appID: UUID) -> GuestContainer? { containers(for: appID).first { $0.id != removedID } }
    private func sanitizeContainerName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultInitialContainerName : trimmed
    }
    private func missingContainerError(id: UUID, stage: String) -> VelaError {
        VelaError.archiveUnsafe(stage: stage, summary: "Data container \(id.uuidString.prefix(8)) could not be found.", code: "CONTAINER_NOT_FOUND")
    }

    private func activeSessionLockedError(containerName: String, stage: String) -> VelaError {
        VelaError(
            category: .guestIsolationBlocked, stage: stage,
            userSummary: "\(containerName) is currently in use by an active guest session.",
            correctiveAction: "Close the running guest session before modifying or removing its data container.",
            technicalCode: "CONTAINER_LOCKED_BY_ACTIVE_SESSION", isRetryable: true
        )
    }

    private func persist() async {
        guard let fileStore else { return }
        let snapshot = PersistedGuestContainerSnapshot(containers: Array(containersByID.values), activeSelectionByApp: activeSelectionByApp)
        try? await fileStore.save(snapshot, to: persistencePath)
    }
}
