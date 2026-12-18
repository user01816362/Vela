import AppIntents
import CoreSpotlight
import Foundation
import os
import VelaCore
import VelaSigning

/// Thread-safe `Sendable` dependency store registered in `VelaApp.init()` via
/// `AppDependencyManager.shared.add(dependency: VelaIntentStore.shared)`.
/// Strictly filters out `isHidden == true` apps so hidden apps never leak to Spotlight or Shortcuts.
public final class VelaIntentStore: Sendable {
    public static let shared = VelaIntentStore()

    private struct Storage: Sendable {
        var recordsByID: [UUID: AppRecord] = [:]
        var refreshHandler: (@Sendable (UUID?) async throws -> RefreshBatchResult?)?
    }

    private let state = OSAllocatedUnfairLock(initialState: Storage())

    public init() {}

    public func updateRecords(_ records: [AppRecord]) {
        state.withLock { storage in
            storage.recordsByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        }
    }

    public func setRefreshHandler(_ handler: (@Sendable (UUID?) async throws -> RefreshBatchResult?)?) {
        state.withLock { storage in
            storage.refreshHandler = handler
        }
    }

    public func invokeRefreshHandler(targetAppID: UUID?) async throws -> RefreshBatchResult? {
        let handler = state.withLock { $0.refreshHandler }
        return try await handler?(targetAppID)
    }

    /// Returns only visible (`!isHidden`) records sorted deterministically.
    public func visibleRecords() -> [AppRecord] {
        state.withLock { storage in
            storage.recordsByID.values
                .filter { !$0.isHidden }
                .sorted { lhs, rhs in
                    if lhs.displayName != rhs.displayName {
                        return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
                    }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
        }
    }

    /// Batched lookup strictly excluding hidden apps.
    public func visibleRecords(for identifiers: [UUID]) -> [AppRecord] {
        state.withLock { storage in
            identifiers.compactMap { id in
                guard let record = storage.recordsByID[id], !record.isHidden else {
                    return nil
                }
                return record
            }
        }
    }

    /// Returns visible installed device apps ranked by soonest effective expiry.
    public func expiringInstalledRecords() -> [AppRecord] {
        state.withLock { storage in
            storage.recordsByID.values
                .filter { !$0.isHidden && $0.copyKind == .installedOnDevice }
                .sorted { lhs, rhs in
                    switch (lhs.effectiveExpiryDate, rhs.effectiveExpiryDate) {
                    case (.some(let lDate), .some(let rDate)) where lDate != rDate:
                        return lDate < rDate
                    case (.some, .none):
                        return true
                    case (.none, .some):
                        return false
                    default:
                        return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
                    }
                }
        }
    }
}

/// Spotlight-indexed `AppEntity` representing a visible app in Vela's Library.
/// Hidden apps are never materialized as `VelaAppEntity` instances.
public struct VelaAppEntity: AppEntity, IndexedEntity {
    public let id: UUID
    public let displayName: String
    public let bundleIdentifier: String
    public let copyKind: AppCopyKind
    public let effectiveExpiryDate: Date?

    @ComputedProperty(indexingKey: \.title)
    public var title: String {
        displayName
    }

    @ComputedProperty(indexingKey: \.contentDescription)
    public var spotlightSummary: String {
        "\(bundleIdentifier) · \(copyKind.rawValue)"
    }

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("App", comment: "Singular AppEntity type name for Vela apps."),
        numericFormat: "\(placeholder: .int) apps"
    )

    public static let defaultQuery = VelaAppEntityQuery()

    public var displayRepresentation: DisplayRepresentation {
        let subtitle: LocalizedStringResource
        switch copyKind {
        case .installedOnDevice:
            subtitle = "On Device"
        case .guestInVela:
            subtitle = "In Vela"
        case .signedOutput:
            subtitle = "Signed Output"
        case .savedFile:
            subtitle = "Saved IPA"
        case .inactiveBackup:
            subtitle = "Backup Snapshot"
        }

        return DisplayRepresentation(
            title: "\(displayName)",
            subtitle: subtitle,
            image: DisplayRepresentation.Image(systemName: symbolName)
        )
    }

    private var symbolName: String {
        switch copyKind {
        case .installedOnDevice: "iphone.app.badge.checkmark"
        case .guestInVela: "square.stack.3d.forward.dottedline"
        case .signedOutput: "checkmark.seal"
        case .savedFile: "doc.zipper"
        case .inactiveBackup: "lock.doc"
        }
    }

    public init(record: AppRecord) {
        self.id = record.id
        self.displayName = record.displayName
        self.bundleIdentifier = record.bundleIdentifier
        self.copyKind = record.copyKind
        self.effectiveExpiryDate = record.effectiveExpiryDate
    }
}

/// iOS 27 `IndexedEntityQuery` driving batched lookups, suggestions, and system-requested
/// Spotlight reindexing while strictly excluding hidden apps.
public struct VelaAppEntityQuery: IndexedEntityQuery {
    @Dependency private var store: VelaIntentStore

    public init() {}

    public func entities(for identifiers: [VelaAppEntity.ID]) async throws -> [VelaAppEntity] {
        store.visibleRecords(for: identifiers).map(VelaAppEntity.init(record:))
    }

    public func suggestedEntities() async throws -> [VelaAppEntity] {
        store.visibleRecords().map(VelaAppEntity.init(record:))
    }

    public func reindexEntities(
        for identifiers: [VelaAppEntity.ID],
        indexDescription: CSSearchableIndexDescription
    ) async throws {
        let visible = store.visibleRecords(for: identifiers).map(VelaAppEntity.init(record:))
        let visibleIDs = Set(visible.map(\.id))
        let hiddenOrRemoved = identifiers.filter { !visibleIDs.contains($0) }
        let index = CSSearchableIndex.default()

        if !hiddenOrRemoved.isEmpty {
            try await index.deleteAppEntities(identifiedBy: hiddenOrRemoved, ofType: VelaAppEntity.self)
        }
        if !visible.isEmpty {
            try await index.indexAppEntities(visible)
        }
    }

    public func reindexAllEntities(
        indexDescription: CSSearchableIndexDescription
    ) async throws {
        let visible = store.visibleRecords().map(VelaAppEntity.init(record:))
        let index = CSSearchableIndex.default()
        try await index.deleteAppEntities(ofType: VelaAppEntity.self)
        if !visible.isEmpty {
            try await index.indexAppEntities(visible)
        }
    }
}
