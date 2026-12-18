import Foundation

public enum SessionState: String, Sendable, Codable, Hashable, CaseIterable {
    case signedIn
    case needs2FA
    case needsReauth
    case signedOut
}

public struct StoreAccount: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public var maskedEmail: String
    public var accountCountryCode: String
    public var sessionState: SessionState
    public var lastAuthenticatedAt: Date?
    public var isPurchasingDefault: Bool

    public init(
        id: String,
        maskedEmail: String,
        accountCountryCode: String,
        sessionState: SessionState = .signedIn,
        lastAuthenticatedAt: Date? = nil,
        isPurchasingDefault: Bool = false
    ) {
        self.id = id
        self.maskedEmail = maskedEmail
        self.accountCountryCode = accountCountryCode.uppercased()
        self.sessionState = sessionState
        self.lastAuthenticatedAt = lastAuthenticatedAt
        self.isPurchasingDefault = isPurchasingDefault
    }

    public static func maskEmail(_ rawEmail: String) -> String {
        let trimmed = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let atIndex = trimmed.firstIndex(of: "@") else {
            return trimmed.isEmpty ? "•••" : "\(trimmed.prefix(1))•••"
        }
        let localPart = trimmed[..<atIndex]
        let domainPart = trimmed[trimmed.index(after: atIndex)...]
        guard !localPart.isEmpty, !domainPart.isEmpty else {
            return "•••"
        }
        return "\(localPart.prefix(1))•••@\(domainPart)"
    }
}

public struct AccountSwitchBlock: Sendable, Codable, Hashable {
    public let currentAccountID: String
    public let requestedAccountID: String
    public let reason: String
    public let offerFinishFirst: Bool
    public let activeOperationDescription: String

    public init(
        currentAccountID: String,
        requestedAccountID: String,
        reason: String,
        offerFinishFirst: Bool = true,
        activeOperationDescription: String
    ) {
        self.currentAccountID = currentAccountID
        self.requestedAccountID = requestedAccountID
        self.reason = reason
        self.offerFinishFirst = offerFinishFirst
        self.activeOperationDescription = activeOperationDescription
    }
}

public enum AccountSwitchOutcome: Sendable, Codable, Hashable {
    case switched(StoreAccount)
    case blocked(AccountSwitchBlock)
    case accountNotFound(String)
}

/// Keeps browsing storefront region, active purchasing account, and developer signing team
/// strictly independent so mutating one never mutates the others (P4).
public struct StoreContextBinding: Sendable, Codable, Hashable {
    public let browsingRegionCode: String
    public let activePurchasingAccountID: String?
    public let activeSigningTeamID: String?

    public init(
        browsingRegionCode: String,
        activePurchasingAccountID: String?,
        activeSigningTeamID: String?
    ) {
        self.browsingRegionCode = browsingRegionCode.uppercased()
        self.activePurchasingAccountID = activePurchasingAccountID
        self.activeSigningTeamID = activeSigningTeamID
    }
}

public struct AccountScopedCacheEntry: Sendable, Codable, Hashable {
    public let accountID: String
    public let cacheKey: String
    public let payloadDigest: String
    public let cachedAt: Date
    public let itemBundleIDs: [String]

    public init(
        accountID: String,
        cacheKey: String,
        payloadDigest: String,
        cachedAt: Date = Date(),
        itemBundleIDs: [String] = []
    ) {
        self.accountID = accountID
        self.cacheKey = cacheKey
        self.payloadDigest = payloadDigest
        self.cachedAt = cachedAt
        self.itemBundleIDs = itemBundleIDs
    }
}

public struct StoreSearchResultItem: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let bundleIdentifier: String
    public let title: String
    public let publisherName: String
    public let regionCode: String
    public let sourceID: String
    /// Catalog visibility in a region never implies ownership unless explicitly verified (P4).
    public let ownershipVerified: Bool

    public init(
        id: String,
        bundleIdentifier: String,
        title: String,
        publisherName: String,
        regionCode: String,
        sourceID: String,
        ownershipVerified: Bool = false
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.publisherName = publisherName
        self.regionCode = regionCode.uppercased()
        self.sourceID = sourceID
        self.ownershipVerified = ownershipVerified
    }
}

public struct StoreSearchResponse: Sendable, Codable, Hashable {
    public let requestGeneration: UInt64
    public let browsingRegionCode: String
    public let accountID: String?
    public let query: String
    public let items: [StoreSearchResultItem]

    public init(
        requestGeneration: UInt64,
        browsingRegionCode: String,
        accountID: String?,
        query: String,
        items: [StoreSearchResultItem]
    ) {
        self.requestGeneration = requestGeneration
        self.browsingRegionCode = browsingRegionCode.uppercased()
        self.accountID = accountID
        self.query = query
        self.items = items
    }
}

public struct StoreSearchCoordinatorState: Sendable, Codable, Hashable {
    public let currentGeneration: UInt64
    public let activeRegionCode: String
    public let activeAccountID: String?
    public let activeQuery: String
    public let results: [StoreSearchResultItem]
    public let preservedScrollAnchorID: String?

    public init(
        currentGeneration: UInt64,
        activeRegionCode: String,
        activeAccountID: String?,
        activeQuery: String,
        results: [StoreSearchResultItem],
        preservedScrollAnchorID: String?
    ) {
        self.currentGeneration = currentGeneration
        self.activeRegionCode = activeRegionCode.uppercased()
        self.activeAccountID = activeAccountID
        self.activeQuery = activeQuery
        self.results = results
        self.preservedScrollAnchorID = preservedScrollAnchorID
    }
}
