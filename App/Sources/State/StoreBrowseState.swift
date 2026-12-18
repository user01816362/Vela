import Foundation
import Observation
import VelaCore
import VelaStore

public enum StoreSectionScope: String, Sendable, Hashable, CaseIterable, Identifiable {
    case discover
    case owned
    case sources
    case updates

    public var id: String { rawValue }
}

/// Focused `@Observable` state for Store browsing, region/account separation, and sources (V04–V06).
@MainActor
@Observable
public final class StoreBrowseState {
    public var selectedScope: StoreSectionScope = .discover
    public var searchQuery: String = "" {
        didSet { recomputeFilteredListings() }
    }
    public var browsingRegionCode: String = "US"
    public var accounts: [StoreAccount] = []
    public var activePurchasingAccountID: String?
    public var accountSwitchBlock: AccountSwitchBlock?
    public var registeredSources: [RegisteredSourceDescriptor] = []
    public var sourceFolders: [SourceFolder] = [] {
        didSet { recomputeFilteredListings() }
    }
    public var selectedFolderID: UUID? = nil {
        didSet { recomputeFilteredListings() }
    }
    public var feedsBySourceID: [String: AltSourceFeed] = [:] {
        didSet { recomputeFilteredListings() }
    }
    public var lastBatchRefreshResult: SourceBatchRefreshResult?
    public var pendingDomainChange: DomainChangeComparison?
    public var preservedScrollAnchorID: String?
    public var isRefreshingSources: Bool = false

    public var catalogResults: [AppStoreCatalogItem] = []
    public var isSearchingCatalog: Bool = false
    public var catalogSearchError: String? = nil
    public var updateCandidates: [SourceUpdateCandidate] = []
    public var activeTransferIDByJobID: [UUID: UUID] = [:]
    public var downloadedFileURLByJobID: [UUID: URL] = [:]
    public var pausedJobIDs: Set<UUID> = []
    public var trustedDomainOverrides: Set<String> = []

    public private(set) var filteredListings: [(source: AltSourceFeed, listing: SourceAppListing)] = []
    public private(set) var availableScopes: [StoreSectionScope] = [.discover, .owned, .sources]

    public let storefrontCatalog: StorefrontCatalog = .appleAppStore
    @ObservationIgnored public let catalogClient = AppStoreCatalogClient()
    @ObservationIgnored public var liveDownloader: LiveTransferDownloader? = nil
    @ObservationIgnored public var catalogSearchTask: Task<Void, Never>? = nil
    @ObservationIgnored public var activeDownloadTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored public var hasModifiedFoldersLocally: Bool = false

    public init() {}

    public var activeRegion: StorefrontRegion {
        storefrontCatalog.region(forCode: browsingRegionCode)
            ?? StorefrontRegion(
                code: "US",
                englishName: "United States",
                localizedName: "United States",
                flagEmoji: "🇺🇸",
                currencyCode: "USD"
            )
    }

    public var activePurchasingAccount: StoreAccount? {
        guard let activePurchasingAccountID else { return nil }
        return accounts.first { $0.id == activePurchasingAccountID }
    }

    public var feeds: [AltSourceFeed] {
        feedsBySourceID.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public var filteredRegisteredSources: [RegisteredSourceDescriptor] {
        guard let allowed = activeFolderSourceIDs else { return registeredSources }
        return registeredSources.filter { allowed.contains($0.id) }
    }

    public var recentSourceNews: [(source: AltSourceFeed, entry: SourceNewsEntry)] {
        let allowed = activeFolderSourceIDs
        var items: [(source: AltSourceFeed, entry: SourceNewsEntry)] = []
        for feed in feeds {
            if let allowed, !allowed.contains(feed.id) { continue }
            for entry in feed.news {
                items.append((feed, entry))
            }
        }
        return items.sorted { lhs, rhs in
            let leftDate = lhs.entry.dateString ?? ""
            let rightDate = rhs.entry.dateString ?? ""
            if leftDate != rightDate {
                return leftDate > rightDate
            }
            return lhs.entry.title.localizedCaseInsensitiveCompare(rhs.entry.title) == .orderedAscending
        }
    }

    public func listing(sourceID: String, bundleIdentifier: String) -> (AltSourceFeed, SourceAppListing)? {
        guard let feed = feedsBySourceID[sourceID],
              let item = feed.apps.first(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return nil
        }
        return (feed, item)
    }

    public func listing(
        forBundleIdentifier bundleIdentifier: String,
        preferredSourceID: String? = nil
    ) -> SourceAppListing? {
        if let preferredSourceID,
           let direct = listing(sourceID: preferredSourceID, bundleIdentifier: bundleIdentifier)?.1 {
            return direct
        }
        return feeds.flatMap(\.apps).first { $0.bundleIdentifier == bundleIdentifier }
    }

    public func folderNames(forSourceID sourceID: String) -> [String] {
        sourceFolders
            .filter { $0.sourceIDs.contains(sourceID) }
            .map(\.name)
    }

    public func isSource(_ sourceID: String, inFolder folderID: UUID) -> Bool {
        sourceFolders.first(where: { $0.id == folderID })?.sourceIDs.contains(sourceID) ?? false
    }

    public func isOriginTrusted(bundleID: String, domain: String) -> Bool {
        trustedDomainOverrides.contains("\(bundleID.lowercased())::\(domain.lowercased())")
    }

    public func markOriginTrusted(bundleID: String, domain: String) {
        trustedDomainOverrides.insert("\(bundleID.lowercased())::\(domain.lowercased())")
    }

    public func clearTransferTracking(for jobIDs: Set<UUID>) {
        for id in jobIDs {
            activeTransferIDByJobID.removeValue(forKey: id)
            downloadedFileURLByJobID.removeValue(forKey: id)
            pausedJobIDs.remove(id)
        }
    }

    public func updateAvailableScopes(hasUpdates: Bool) {
        let shouldShowUpdates = hasUpdates || !updateCandidates.isEmpty
        availableScopes = shouldShowUpdates
            ? [.discover, .owned, .sources, .updates]
            : [.discover, .owned, .sources]
        if !availableScopes.contains(selectedScope) {
            selectedScope = .discover
        }
    }

    private var activeFolderSourceIDs: Set<String>? {
        guard let selectedFolderID,
              let folder = sourceFolders.first(where: { $0.id == selectedFolderID }) else {
            return nil
        }
        return Set(folder.sourceIDs)
    }

    private func recomputeFilteredListings() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedSourceIDs = activeFolderSourceIDs
        var pairs: [(source: AltSourceFeed, listing: SourceAppListing)] = []
        for feed in feeds {
            if let allowedSourceIDs, !allowedSourceIDs.contains(feed.id) {
                continue
            }
            for app in feed.apps {
                if query.isEmpty
                    || app.name.localizedCaseInsensitiveContains(query)
                    || app.bundleIdentifier.localizedCaseInsensitiveContains(query)
                    || app.developerName.localizedCaseInsensitiveContains(query)
                    || (app.subtitle?.localizedCaseInsensitiveContains(query) ?? false) {
                    pairs.append((feed, app))
                }
            }
        }
        filteredListings = pairs
    }
}
