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
    public var sourceFolders: [SourceFolder] = []
    public var feedsBySourceID: [String: AltSourceFeed] = [:] {
        didSet { recomputeFilteredListings() }
    }
    public var lastBatchRefreshResult: SourceBatchRefreshResult?
    public var pendingDomainChange: DomainChangeComparison?
    public var preservedScrollAnchorID: String?
    public var isRefreshingSources: Bool = false

    public private(set) var filteredListings: [(source: AltSourceFeed, listing: SourceAppListing)] = []
    public private(set) var availableScopes: [StoreSectionScope] = [.discover, .owned, .sources]

    public let storefrontCatalog: StorefrontCatalog = .appleAppStore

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

    public func listing(sourceID: String, bundleIdentifier: String) -> (AltSourceFeed, SourceAppListing)? {
        guard let feed = feedsBySourceID[sourceID],
              let item = feed.apps.first(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return nil
        }
        return (feed, item)
    }

    public func updateAvailableScopes(hasUpdates: Bool) {
        availableScopes = hasUpdates
            ? [.discover, .owned, .sources, .updates]
            : [.discover, .owned, .sources]
        if !availableScopes.contains(selectedScope) {
            selectedScope = .discover
        }
    }

    private func recomputeFilteredListings() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var pairs: [(source: AltSourceFeed, listing: SourceAppListing)] = []
        for feed in feedsBySourceID.values.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
            for app in feed.apps {
                if query.isEmpty
                    || app.name.localizedCaseInsensitiveContains(query)
                    || app.bundleIdentifier.localizedCaseInsensitiveContains(query)
                    || app.developerName.localizedCaseInsensitiveContains(query) {
                    pairs.append((feed, app))
                }
            }
        }
        filteredListings = pairs
    }
}
