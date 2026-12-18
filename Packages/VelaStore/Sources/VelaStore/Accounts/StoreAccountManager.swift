import Foundation
import VelaCore

private struct InteractiveAuthorizationState: Sendable, Hashable {
    let accountID: String
    let operationDescription: String
}

/// Actor managing multiple Apple Accounts with isolated sessions, independent browsing
/// storefront region and developer signing team bindings, account-scoped cache eviction,
/// and generation-token search race protection (P4).
public actor StoreAccountManager {
    private var accounts: [String: StoreAccount] = [:]
    private var browsingRegionCode: String
    private var activePurchasingAccountID: String?
    private var activeSigningTeamID: String?
    private var activeInteractiveAuthorization: InteractiveAuthorizationState?
    private var inFlightTransferAccounts: [UUID: String] = [:]
    private var accountScopedCache: [String: [String: AccountScopedCacheEntry]] = [:]

    private var searchGeneration: UInt64 = 0
    private var activeSearchQuery: String = ""
    private var activeSearchResults: [StoreSearchResultItem] = []
    private var preservedScrollAnchorID: String?

    public init(
        initialBrowsingRegionCode: String = "US",
        initialSigningTeamID: String? = nil,
        initialAccounts: [StoreAccount] = []
    ) {
        self.browsingRegionCode = initialBrowsingRegionCode.uppercased()
        self.activeSigningTeamID = initialSigningTeamID
        for account in initialAccounts {
            self.accounts[account.id] = account
            if account.isPurchasingDefault, self.activePurchasingAccountID == nil {
                self.activePurchasingAccountID = account.id
            }
        }
    }

    public func upsertAccount(_ account: StoreAccount) {
        var normalized = account
        normalized.accountCountryCode = account.accountCountryCode.uppercased()

        if normalized.isPurchasingDefault {
            for key in accounts.keys where key != normalized.id {
                accounts[key]?.isPurchasingDefault = false
            }
            activePurchasingAccountID = normalized.id
        } else if activePurchasingAccountID == nil, normalized.sessionState == .signedIn {
            normalized.isPurchasingDefault = true
            activePurchasingAccountID = normalized.id
        }

        accounts[normalized.id] = normalized
    }

    public func allAccounts() -> [StoreAccount] {
        accounts.values.sorted { lhs, rhs in
            if lhs.isPurchasingDefault != rhs.isPurchasingDefault {
                return lhs.isPurchasingDefault && !rhs.isPurchasingDefault
            }
            return lhs.id < rhs.id
        }
    }

    public func account(id: String) -> StoreAccount? {
        accounts[id]
    }

    public func activePurchasingAccount() -> StoreAccount? {
        guard let activePurchasingAccountID else { return nil }
        return accounts[activePurchasingAccountID]
    }

    public func contextBinding() -> StoreContextBinding {
        StoreContextBinding(
            browsingRegionCode: browsingRegionCode,
            activePurchasingAccountID: activePurchasingAccountID,
            activeSigningTeamID: activeSigningTeamID
        )
    }

    /// Changes the storefront browsing region ONLY.
    /// Never mutates any account's `accountCountryCode`, active purchasing account, or developer signing team.
    public func setBrowsingRegion(_ regionCode: String) {
        let normalized = regionCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty else { return }
        guard normalized != browsingRegionCode else { return }

        browsingRegionCode = normalized
        searchGeneration &+= 1
        activeSearchResults = []
        preservedScrollAnchorID = nil
    }

    /// Updates the developer signing team independently of Store accounts and browsing region.
    public func setSigningTeam(_ teamID: String?) {
        activeSigningTeamID = teamID
    }

    public func beginInteractiveAuthorization(for accountID: String, operationDescription: String) {
        activeInteractiveAuthorization = InteractiveAuthorizationState(
            accountID: accountID,
            operationDescription: operationDescription
        )
    }

    public func finishInteractiveAuthorization(for accountID: String) {
        if activeInteractiveAuthorization?.accountID == accountID {
            activeInteractiveAuthorization = nil
        }
    }

    /// Switches the active purchasing account without crossing sessions, mutating signing team,
    /// changing browsing region, or relabeling in-flight downloads.
    /// Rejects switching if an interactive authorization step would be interrupted.
    public func switchPurchasingAccount(to accountID: String) -> AccountSwitchOutcome {
        guard let target = accounts[accountID] else {
            return .accountNotFound(accountID)
        }

        if let auth = activeInteractiveAuthorization, auth.accountID != accountID {
            return .blocked(
                AccountSwitchBlock(
                    currentAccountID: auth.accountID,
                    requestedAccountID: accountID,
                    reason: "Switching accounts now would interrupt \(auth.operationDescription).",
                    offerFinishFirst: true,
                    activeOperationDescription: auth.operationDescription
                )
            )
        }

        if let currentID = activePurchasingAccountID,
           currentID != accountID,
           let currentAccount = accounts[currentID],
           currentAccount.sessionState == .needs2FA {
            return .blocked(
                AccountSwitchBlock(
                    currentAccountID: currentID,
                    requestedAccountID: accountID,
                    reason: "Finish two-factor verification for \(currentAccount.maskedEmail) before switching accounts.",
                    offerFinishFirst: true,
                    activeOperationDescription: "Two-factor verification"
                )
            )
        }

        for key in accounts.keys {
            accounts[key]?.isPurchasingDefault = (key == accountID)
        }
        activePurchasingAccountID = accountID
        searchGeneration &+= 1
        activeSearchResults = []
        preservedScrollAnchorID = nil

        return .switched(accounts[accountID] ?? target)
    }

    public func updateSessionState(
        for accountID: String,
        to state: SessionState,
        authenticatedAt: Date? = nil
    ) -> StoreAccount? {
        guard var account = accounts[accountID] else { return nil }
        account.sessionState = state
        if let authenticatedAt {
            account.lastAuthenticatedAt = authenticatedAt
        }
        accounts[accountID] = account
        if state == .signedIn, activeInteractiveAuthorization?.accountID == accountID {
            activeInteractiveAuthorization = nil
        }
        return account
    }

    /// Signs out an account, evicts all of its cached private results, and leaves
    /// developer signing team, browsing region, and other accounts intact.
    @discardableResult
    public func signOut(accountID: String) -> Int {
        if var account = accounts[accountID] {
            account.sessionState = .signedOut
            account.isPurchasingDefault = false
            accounts[accountID] = account
        }

        if activeInteractiveAuthorization?.accountID == accountID {
            activeInteractiveAuthorization = nil
        }

        let evictedCount = accountScopedCache.removeValue(forKey: accountID)?.count ?? 0

        if activePurchasingAccountID == accountID {
            activePurchasingAccountID = nil
            searchGeneration &+= 1
            activeSearchResults = []
            preservedScrollAnchorID = nil
        }

        return evictedCount
    }

    /// Binds a transfer permanently to its originating account so subsequent account switches
    /// never relabel or hijack in-flight downloads.
    public func bindTransfer(_ transferID: UUID, toAccountID accountID: String) {
        if inFlightTransferAccounts[transferID] == nil {
            inFlightTransferAccounts[transferID] = accountID
        }
    }

    public func releaseTransferBinding(_ transferID: UUID) {
        inFlightTransferAccounts.removeValue(forKey: transferID)
    }

    public func originatingAccountID(for transferID: UUID) -> String? {
        inFlightTransferAccounts[transferID]
    }

    /// Displays `"Downloading with a•••@example.com"` ONLY in an authorized private view (P4).
    public func downloadAttributionLabel(
        for transferID: UUID,
        inAuthorizedPrivateView: Bool
    ) -> String? {
        guard inAuthorizedPrivateView,
              let ownerID = inFlightTransferAccounts[transferID],
              let account = accounts[ownerID],
              account.sessionState != .signedOut else {
            return nil
        }
        return "Downloading with \(account.maskedEmail)"
    }

    public func storeCacheEntry(_ entry: AccountScopedCacheEntry) throws {
        guard let account = accounts[entry.accountID], account.sessionState == .signedIn else {
            throw VelaError.credentialMissing(
                stage: "account_cache_write",
                summary: "Private results can only be cached for a signed-in account.",
                action: "Sign in to this account and try again.",
                code: "ACCOUNT_NOT_SIGNED_IN"
            )
        }
        var bucket = accountScopedCache[entry.accountID] ?? [:]
        bucket[entry.cacheKey] = entry
        accountScopedCache[entry.accountID] = bucket
    }

    public func cachedEntries(for accountID: String) -> [AccountScopedCacheEntry] {
        guard let bucket = accountScopedCache[accountID] else { return [] }
        return bucket.values.sorted { $0.cacheKey < $1.cacheKey }
    }

    /// Begins a new region/account-scoped search and returns a monotonically increasing generation token.
    public func beginSearch(query: String, scrollAnchorID: String? = nil) -> UInt64 {
        searchGeneration &+= 1
        activeSearchQuery = query
        preservedScrollAnchorID = scrollAnchorID
        return searchGeneration
    }

    public func updateScrollAnchor(_ anchorID: String?) {
        preservedScrollAnchorID = anchorID
    }

    /// Applies an asynchronous search response ONLY if its generation, browsing region, and account
    /// still match the active context. Stale responses from Region/Account A delivered after
    /// switching to B are ignored cleanly without disturbing B's results or scroll position (P4).
    @discardableResult
    public func applySearchResponse(_ response: StoreSearchResponse) -> Bool {
        guard response.requestGeneration == searchGeneration,
              response.browsingRegionCode == browsingRegionCode,
              response.accountID == activePurchasingAccountID else {
            return false
        }
        activeSearchQuery = response.query
        activeSearchResults = response.items
        return true
    }

    public func currentSearchState() -> StoreSearchCoordinatorState {
        StoreSearchCoordinatorState(
            currentGeneration: searchGeneration,
            activeRegionCode: browsingRegionCode,
            activeAccountID: activePurchasingAccountID,
            activeQuery: activeSearchQuery,
            results: activeSearchResults,
            preservedScrollAnchorID: preservedScrollAnchorID
        )
    }
}
