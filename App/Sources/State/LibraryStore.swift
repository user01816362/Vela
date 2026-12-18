import Foundation
import Observation
import VelaCore
import VelaGuests
import VelaSigning

public enum LibraryFilterScope: String, Sendable, Hashable, CaseIterable, Identifiable {
    case all
    case onDevice
    case inVela
    case files
    case updates

    public var id: String { rawValue }
}

public struct LibraryIssueBanner: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable, Equatable, Hashable {
        case expiringSoon
        case blocker
        case restoreIncomplete
    }

    public let kind: Kind
    public let appID: UUID?
    public let title: LocalizedStringResource
    public let detail: String?
    public let actionTitle: LocalizedStringResource
    public let routeTarget: VelaRouteTarget

    public init(
        kind: Kind,
        appID: UUID?,
        title: LocalizedStringResource,
        detail: String? = nil,
        actionTitle: LocalizedStringResource,
        routeTarget: VelaRouteTarget
    ) {
        self.kind = kind
        self.appID = appID
        self.title = title
        self.detail = detail
        self.actionTitle = actionTitle
        self.routeTarget = routeTarget
    }
}

/// Focused `@Observable` store for Library records, filters, and consequential banners (V01/V02).
@MainActor
@Observable
public final class LibraryStore {
    public var records: [AppRecord] = [] {
        didSet {
            VelaIntentStore.shared.updateRecords(records)
            recomputeDerivedState()
        }
    }
    public var selectedFilter: LibraryFilterScope = .all {
        didSet { recomputeDerivedState() }
    }
    public var searchText: String = "" {
        didSet { recomputeDerivedState() }
    }
    public var updateAvailableAppIDs: Set<UUID> = [] {
        didSet { recomputeDerivedState() }
    }
    public var containersByAppID: [UUID: [GuestContainer]] = [:]
    public var activeContainerNameByAppID: [UUID: String] = [:]
    public var isHiddenUnlocked: Bool = false {
        didSet { recomputeDerivedState() }
    }

    public private(set) var visibleRecords: [AppRecord] = []
    public private(set) var availableFilters: [LibraryFilterScope] = [.all]
    public private(set) var consequentialBanner: LibraryIssueBanner?
    public private(set) var occupiedDeviceSlotCount: Int = 0

    private let fileStore: AtomicFileStore?
    private let persistencePath = "Library/records.json"

    public init(fileStore: AtomicFileStore? = nil) {
        self.fileStore = fileStore
    }

    public func loadPersisted() async {
        guard let fileStore else { return }
        if let loaded = try? await fileStore.load([AppRecord].self, from: persistencePath),
           let items = loaded.value {
            records = items
        }
    }

    public func persist() {
        guard let fileStore else { return }
        let snapshot = records
        let path = persistencePath
        Task {
            try? await fileStore.save(snapshot, to: path)
        }
    }

    public func upsert(_ record: AppRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
        }
        persist()
    }

    public func removeRecord(id: UUID) {
        records.removeAll { $0.id == id }
        updateAvailableAppIDs.remove(id)
        persist()
    }

    public func record(id: UUID) -> AppRecord? {
        records.first { $0.id == id }
    }

    public func updateConsequentialBanner(
        activeJobs: [JobRecord],
        signingReadinessByAppID: [UUID: SigningReadinessReport],
        now: Date = Date()
    ) {
        if let restoreJob = activeJobs.first(where: { $0.stage == .restoreIncomplete }) {
            consequentialBanner = LibraryIssueBanner(
                kind: .restoreIncomplete,
                appID: restoreJob.appID,
                title: "\(restoreJob.appName) · Restore incomplete",
                detail: restoreJob.errorSummary,
                actionTitle: "Retry Restore",
                routeTarget: .job(jobID: restoreJob.id, accountScope: restoreJob.accountID)
            )
            return
        }

        let visible = records.filter { isHiddenUnlocked || !$0.isHidden }
        let expiringSoon = visible
            .filter { $0.copyKind == .installedOnDevice }
            .compactMap { record -> (AppRecord, Date)? in
                guard let expiry = record.effectiveExpiryDate else { return nil }
                return (record, expiry)
            }
            .filter { $0.1.timeIntervalSince(now) <= 48 * 3600 }
            .sorted { $0.1 < $1.1 }

        if let urgent = expiringSoon.first {
            let hasBlocker = signingReadinessByAppID[urgent.0.id]?.readiness == .blocked
            consequentialBanner = LibraryIssueBanner(
                kind: hasBlocker ? .blocker : .expiringSoon,
                appID: urgent.0.id,
                title: "\(urgent.0.displayName) expires soon",
                detail: hasBlocker ? signingReadinessByAppID[urgent.0.id]?.blockers.first?.plainLanguageReason : nil,
                actionTitle: hasBlocker ? "Review" : "Refresh",
                routeTarget: hasBlocker
                    ? .libraryApp(appID: urgent.0.id)
                    : .settings(section: SettingsSectionKind.refreshSchedule.rawValue)
            )
            return
        }

        consequentialBanner = nil
    }

    private func recomputeDerivedState() {
        let permitted = records.filter { isHiddenUnlocked || !$0.isHidden }
        occupiedDeviceSlotCount = permitted.filter { $0.copyKind == .installedOnDevice }.count

        var filters: [LibraryFilterScope] = [.all]
        if permitted.contains(where: { $0.copyKind == .installedOnDevice }) {
            filters.append(.onDevice)
        }
        if permitted.contains(where: { $0.copyKind == .guestInVela }) {
            filters.append(.inVela)
        }
        if permitted.contains(where: { $0.copyKind == .savedFile || $0.copyKind == .signedOutput }) {
            filters.append(.files)
        }
        if !updateAvailableAppIDs.isEmpty {
            filters.append(.updates)
        }
        availableFilters = filters
        if !filters.contains(selectedFilter) {
            selectedFilter = .all
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        visibleRecords = permitted.filter { item in
            let matchesScope: Bool
            switch selectedFilter {
            case .all:
                matchesScope = true
            case .onDevice:
                matchesScope = item.copyKind == .installedOnDevice
            case .inVela:
                matchesScope = item.copyKind == .guestInVela
            case .files:
                matchesScope = item.copyKind == .savedFile || item.copyKind == .signedOutput
            case .updates:
                matchesScope = updateAvailableAppIDs.contains(item.id)
            }
            guard matchesScope else { return false }
            guard !query.isEmpty else { return true }
            return item.displayName.localizedCaseInsensitiveContains(query)
                || item.bundleIdentifier.localizedCaseInsensitiveContains(query)
        }
    }
}
