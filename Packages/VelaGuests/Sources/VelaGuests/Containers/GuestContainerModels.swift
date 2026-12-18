import Foundation
import VelaCore

public enum ContainerStorageLocation: Sendable, Codable, Hashable {
    case onThisDevice(relativePath: String)
    case externalLinkedFolder(bookmarkHash: String, displayProvider: String)

    public var isExternal: Bool {
        if case .externalLinkedFolder = self { return true }
        return false
    }

    public var locationDisplayLabel: String {
        switch self {
        case .onThisDevice: return "On This Device"
        case .externalLinkedFolder(_, let displayProvider): return displayProvider
        }
    }
}

public struct GuestContainer: Identifiable, Sendable, Codable, Hashable {
    /// Immutable routing key preserved across renames; deleted IDs never fall back silently.
    public let id: UUID
    public let appID: UUID
    public var name: String
    public var storageLocation: ContainerStorageLocation
    public var isDefault: Bool
    public var credentialGroupID: Int?
    public var isHiddenApp: Bool
    public var createdAt: Date
    public var lastUsedAt: Date
    public var isLockedByActiveSession: Bool

    public init(
        id: UUID = UUID(),
        appID: UUID,
        name: String = "Personal",
        storageLocation: ContainerStorageLocation,
        isDefault: Bool = false,
        credentialGroupID: Int? = nil,
        isHiddenApp: Bool = false,
        createdAt: Date = Date(),
        lastUsedAt: Date = Date(),
        isLockedByActiveSession: Bool = false
    ) {
        self.id = id
        self.appID = appID
        self.name = name
        self.storageLocation = storageLocation
        self.isDefault = isDefault
        self.credentialGroupID = credentialGroupID
        self.isHiddenApp = isHiddenApp
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.isLockedByActiveSession = isLockedByActiveSession
    }
}

public enum ContainerResolutionResult: Sendable, Codable, Hashable {
    case ready(GuestContainer)
    case missingLocation(
        containerID: UUID,
        containerName: String,
        providerLabel: String,
        canReconnect: Bool,
        canChooseAnother: Bool
    )
    case deletedOrUnknown(requestedID: UUID)
}

public enum GuestDataAction: String, Sendable, Codable, Hashable, CaseIterable {
    case detach
    case resetAppData
    case clearSavedSignIns
    case deleteContainer
}

public struct ImpactSummary: Sendable, Codable, Hashable {
    public let action: GuestDataAction
    public let containerID: UUID
    public let containerName: String
    public let isRecommendedDefault: Bool
    public let removesDocuments: Bool
    public let clearsSavedSignIns: Bool
    public let removesExternalFolderFiles: Bool
    public let releasesCredentialGroupImmediately: Bool
    public let preservesContainerRecord: Bool
    public let replacementDefaultContainerID: UUID?
    public let replacementDefaultContainerName: String?
    public let blockedByActiveSession: Bool
    public let summaryText: String

    public init(
        action: GuestDataAction,
        containerID: UUID,
        containerName: String,
        isRecommendedDefault: Bool,
        removesDocuments: Bool,
        clearsSavedSignIns: Bool,
        removesExternalFolderFiles: Bool,
        releasesCredentialGroupImmediately: Bool,
        preservesContainerRecord: Bool,
        replacementDefaultContainerID: UUID? = nil,
        replacementDefaultContainerName: String? = nil,
        blockedByActiveSession: Bool = false,
        summaryText: String
    ) {
        self.action = action
        self.containerID = containerID
        self.containerName = containerName
        self.isRecommendedDefault = isRecommendedDefault
        self.removesDocuments = removesDocuments
        self.clearsSavedSignIns = clearsSavedSignIns
        self.removesExternalFolderFiles = removesExternalFolderFiles
        self.releasesCredentialGroupImmediately = releasesCredentialGroupImmediately
        self.preservesContainerRecord = preservesContainerRecord
        self.replacementDefaultContainerID = replacementDefaultContainerID
        self.replacementDefaultContainerName = replacementDefaultContainerName
        self.blockedByActiveSession = blockedByActiveSession
        self.summaryText = summaryText
    }
}

public struct GuestDataMutationOutcome: Sendable, Codable, Hashable {
    public let action: GuestDataAction
    public let containerID: UUID
    public let replacementDefaultID: UUID?
    public let clearedDocuments: Bool
    public let clearedSavedSignIns: Bool
    public let preservedExternalFolder: Bool
    public let requiresCredentialClearanceBeforeGroupRelease: Bool
    public let summary: String

    public init(
        action: GuestDataAction,
        containerID: UUID,
        replacementDefaultID: UUID?,
        clearedDocuments: Bool,
        clearedSavedSignIns: Bool,
        preservedExternalFolder: Bool,
        requiresCredentialClearanceBeforeGroupRelease: Bool,
        summary: String
    ) {
        self.action = action
        self.containerID = containerID
        self.replacementDefaultID = replacementDefaultID
        self.clearedDocuments = clearedDocuments
        self.clearedSavedSignIns = clearedSavedSignIns
        self.preservedExternalFolder = preservedExternalFolder
        self.requiresCredentialClearanceBeforeGroupRelease = requiresCredentialClearanceBeforeGroupRelease
        self.summary = summary
    }
}

public protocol ExternalFolderAccessibilityChecker: Sendable {
    func isExternalFolderAccessible(bookmarkHash: String) async -> Bool
}

public struct DefaultExternalFolderAccessibilityChecker: ExternalFolderAccessibilityChecker, Sendable {
    public let accessibleBookmarkHashes: Set<String>?
    public let rootDirectory: URL?
    public let bookmarksRelativeDirectory: String
    public let bookmarkResolver: (@Sendable (String) -> Bool)?

    public init(
        accessibleBookmarkHashes: Set<String>? = nil,
        rootDirectory: URL? = nil,
        bookmarksRelativeDirectory: String = "Guests/Bookmarks",
        bookmarkResolver: (@Sendable (String) -> Bool)? = nil
    ) {
        self.accessibleBookmarkHashes = accessibleBookmarkHashes
        self.rootDirectory = rootDirectory?.standardizedFileURL
        self.bookmarksRelativeDirectory = bookmarksRelativeDirectory
        self.bookmarkResolver = bookmarkResolver
    }

    public func isExternalFolderAccessible(bookmarkHash: String) async -> Bool {
        if let accessibleBookmarkHashes { return accessibleBookmarkHashes.contains(bookmarkHash) }
        if let bookmarkResolver { return bookmarkResolver(bookmarkHash) }
        if let rootDirectory {
            return FileSystemExternalFolderAccessibilityChecker.checkAccessibility(
                bookmarkHash: bookmarkHash,
                rootDirectory: rootDirectory,
                bookmarksRelativeDirectory: bookmarksRelativeDirectory
            )
        }
        return !bookmarkHash.isEmpty
    }
}

public struct FileSystemExternalFolderAccessibilityChecker: ExternalFolderAccessibilityChecker, Sendable {
    public let rootDirectory: URL
    public let bookmarksRelativeDirectory: String

    public init(rootDirectory: URL, bookmarksRelativeDirectory: String = "Guests/Bookmarks") {
        self.rootDirectory = rootDirectory.standardizedFileURL
        self.bookmarksRelativeDirectory = bookmarksRelativeDirectory
    }

    public func isExternalFolderAccessible(bookmarkHash: String) async -> Bool {
        Self.checkAccessibility(
            bookmarkHash: bookmarkHash,
            rootDirectory: rootDirectory,
            bookmarksRelativeDirectory: bookmarksRelativeDirectory
        )
    }

    static func bookmarkRelativePath(for bookmarkHash: String, directory: String = "Guests/Bookmarks") -> String? {
        let trimmed = bookmarkHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128,
              trimmed.unicodeScalars.allSatisfy({
                  ($0.value >= 0x30 && $0.value <= 0x39)
                      || ($0.value >= 0x41 && $0.value <= 0x5A)
                      || ($0.value >= 0x61 && $0.value <= 0x7A)
                      || $0 == "-" || $0 == "_"
              }) else {
            return nil
        }
        return "\(directory)/\(trimmed).bookmark"
    }

    static func checkAccessibility(
        bookmarkHash: String,
        rootDirectory: URL,
        bookmarksRelativeDirectory: String = "Guests/Bookmarks"
    ) -> Bool {
        guard let relPath = bookmarkRelativePath(for: bookmarkHash, directory: bookmarksRelativeDirectory),
              let safe = try? SafePath.resolve(relativePath: relPath, inside: rootDirectory, allowNonexistentLeaf: false),
              let data = try? Data(contentsOf: safe.resolvedURL), !data.isEmpty,
              let resolvedURL = resolveBookmarkURL(from: data) else {
            return false
        }
        let accessed = resolvedURL.startAccessingSecurityScopedResource()
        defer { if accessed { resolvedURL.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: resolvedURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return false
        }
        return fm.isReadableFile(atPath: resolvedURL.path)
    }

    private static func resolveBookmarkURL(from data: Data) -> URL? {
        var isStale = false
        #if os(macOS)
        if let scoped = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &isStale) {
            return scoped
        }
        return try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &isStale)
        #else
        return try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
        #endif
    }
}

enum GuestContainerImpactBuilder: Sendable {
    static func build(
        action: GuestDataAction,
        container: GuestContainer,
        replacementDefault: GuestContainer?,
        recommendedAction: GuestDataAction
    ) -> ImpactSummary {
        let isRecommended = (action == recommendedAction)
        let locked = container.isLockedByActiveSession
        switch action {
        case .detach:
            return ImpactSummary(
                action: .detach, containerID: container.id, containerName: container.name,
                isRecommendedDefault: isRecommended, removesDocuments: false, clearsSavedSignIns: false,
                removesExternalFolderFiles: false, releasesCredentialGroupImmediately: false,
                preservesContainerRecord: false, replacementDefaultContainerID: replacementDefault?.id,
                replacementDefaultContainerName: replacementDefault?.name, blockedByActiveSession: locked,
                summaryText: "Detaches \(container.name) from Vela without deleting files in \(container.storageLocation.locationDisplayLabel). Its protected sign-in group remains reserved until sign-ins are explicitly cleared."
            )
        case .resetAppData:
            return ImpactSummary(
                action: .resetAppData, containerID: container.id, containerName: container.name,
                isRecommendedDefault: false, removesDocuments: true, clearsSavedSignIns: false,
                removesExternalFolderFiles: false, releasesCredentialGroupImmediately: false,
                preservesContainerRecord: true, blockedByActiveSession: locked,
                summaryText: "Clears documents, caches, and temporary data inside \(container.name) while keeping the container and saved sign-ins."
            )
        case .clearSavedSignIns:
            return ImpactSummary(
                action: .clearSavedSignIns, containerID: container.id, containerName: container.name,
                isRecommendedDefault: false, removesDocuments: false, clearsSavedSignIns: true,
                removesExternalFolderFiles: false, releasesCredentialGroupImmediately: false,
                preservesContainerRecord: true, blockedByActiveSession: locked,
                summaryText: "Clears saved Keychain sign-ins for \(container.name) while preserving app documents and preferences."
            )
        case .deleteContainer:
            return ImpactSummary(
                action: .deleteContainer, containerID: container.id, containerName: container.name,
                isRecommendedDefault: isRecommended, removesDocuments: !container.storageLocation.isExternal,
                clearsSavedSignIns: true, removesExternalFolderFiles: false,
                releasesCredentialGroupImmediately: false, preservesContainerRecord: false,
                replacementDefaultContainerID: replacementDefault?.id,
                replacementDefaultContainerName: replacementDefault?.name, blockedByActiveSession: locked,
                summaryText: container.storageLocation.isExternal
                    ? "Removes \(container.name) from Vela. External folder files in \(container.storageLocation.locationDisplayLabel) are left intact."
                    : "Deletes \(container.name) and its local app data from this device."
            )
        }
    }
}

struct PersistedGuestContainerSnapshot: Sendable, Codable {
    let containers: [GuestContainer]
    let activeSelectionByApp: [String: UUID]

    init(containers: [GuestContainer], activeSelectionByApp: [UUID: UUID]) {
        self.containers = containers
        self.activeSelectionByApp = Dictionary(activeSelectionByApp.map { ($0.key.uuidString, $0.value) }, uniquingKeysWith: { _, latest in latest })
    }

    func restoredActiveSelections(validContainerIDs: Set<UUID>) -> [UUID: UUID] {
        var result: [UUID: UUID] = [:]
        for (appIDString, containerID) in activeSelectionByApp {
            if let appID = UUID(uuidString: appIDString), validContainerIDs.contains(containerID) {
                result[appID] = containerID
            }
        }
        return result
    }
}
