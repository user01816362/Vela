import Foundation
import Testing
import VelaCore
@testable import VelaStore

@Suite("P4 · Store Accounts, Context Isolation, Search Races, and Storefront Catalog")
struct AccountsAndStorefrontsTests {
    @Test("P4: Changing browsing region never mutates purchasing account country or signing team")
    func regionSwitchNeverMutatesAccountOrSigningTeam() async {
        let manager = StoreAccountManager(
            initialBrowsingRegionCode: "US",
            initialSigningTeamID: "TEAMDEV999",
            initialAccounts: [
                StoreAccount(
                    id: "acct-us",
                    maskedEmail: StoreAccount.maskEmail("alex@example.com"),
                    accountCountryCode: "US",
                    sessionState: .signedIn,
                    lastAuthenticatedAt: Date(),
                    isPurchasingDefault: true
                ),
            ]
        )

        await manager.setBrowsingRegion("JP")
        let bindingAfterRegion = await manager.contextBinding()
        let account = await manager.account(id: "acct-us")

        #expect(bindingAfterRegion.browsingRegionCode == "JP")
        #expect(bindingAfterRegion.activePurchasingAccountID == "acct-us")
        #expect(bindingAfterRegion.activeSigningTeamID == "TEAMDEV999")
        #expect(account?.accountCountryCode == "US")
        #expect(account?.maskedEmail == "a•••@example.com")

        // Changing signing team leaves browsing region and purchasing account unchanged.
        await manager.setSigningTeam("TEAMPAID88")
        let bindingAfterTeam = await manager.contextBinding()
        #expect(bindingAfterTeam.browsingRegionCode == "JP")
        #expect(bindingAfterTeam.activePurchasingAccountID == "acct-us")
        #expect(bindingAfterTeam.activeSigningTeamID == "TEAMPAID88")
    }

    @Test("P4: Search A -> switch to B -> deliver A last leaves B's results and scroll position intact")
    func staleSearchResponseFromRegionAIsIgnoredAfterSwitchingToB() async {
        let manager = StoreAccountManager(initialBrowsingRegionCode: "US")
        let genA = await manager.beginSearch(query: "Reader", scrollAnchorID: "us-item-1")

        await manager.setBrowsingRegion("SA")
        let genB = await manager.beginSearch(query: "Reader", scrollAnchorID: "sa-item-4")

        let responseB = StoreSearchResponse(
            requestGeneration: genB,
            browsingRegionCode: "SA",
            accountID: nil,
            query: "Reader",
            items: [
                StoreSearchResultItem(
                    id: "sa-item-4",
                    bundleIdentifier: "com.example.reader.sa",
                    title: "Reader SA",
                    publisherName: "Example Books",
                    regionCode: "SA",
                    sourceID: "appstore-sa",
                    ownershipVerified: false
                ),
            ]
        )
        let appliedB = await manager.applySearchResponse(responseB)
        #expect(appliedB)
        await manager.updateScrollAnchor("sa-item-4")

        // Late delivery of Region A response must be ignored cleanly.
        let lateResponseA = StoreSearchResponse(
            requestGeneration: genA,
            browsingRegionCode: "US",
            accountID: nil,
            query: "Reader",
            items: [
                StoreSearchResultItem(
                    id: "us-item-1",
                    bundleIdentifier: "com.example.reader.us",
                    title: "Reader US",
                    publisherName: "Example Books",
                    regionCode: "US",
                    sourceID: "appstore-us",
                    ownershipVerified: false
                ),
            ]
        )
        let appliedA = await manager.applySearchResponse(lateResponseA)
        #expect(!appliedA)

        let state = await manager.currentSearchState()
        #expect(state.activeRegionCode == "SA")
        #expect(state.preservedScrollAnchorID == "sa-item-4")
        #expect(state.results.count == 1)
        #expect(state.results.first?.id == "sa-item-4")
        #expect(state.results.first?.ownershipVerified == false)
    }

    @Test("P4: Interactive authorization blocks account switch with Finish First and preserves in-flight download owner")
    func interactiveAuthBlocksSwitchAndInFlightDownloadKeepsOriginalOwner() async {
        let manager = StoreAccountManager(
            initialBrowsingRegionCode: "US",
            initialSigningTeamID: "TEAM123456",
            initialAccounts: [
                StoreAccount(id: "acct-a", maskedEmail: "a•••@example.com", accountCountryCode: "US", sessionState: .signedIn, isPurchasingDefault: true),
                StoreAccount(id: "acct-b", maskedEmail: "b•••@example.com", accountCountryCode: "JP", sessionState: .signedIn, isPurchasingDefault: false),
            ]
        )

        let transferID = UUID()
        await manager.bindTransfer(transferID, toAccountID: "acct-a")
        await manager.beginInteractiveAuthorization(for: "acct-a", operationDescription: "Apple Account 2FA")

        let blockedOutcome = await manager.switchPurchasingAccount(to: "acct-b")
        guard case .blocked(let block) = blockedOutcome else {
            Issue.record("Expected account switch to be blocked during interactive authorization.")
            return
        }
        #expect(block.offerFinishFirst)
        #expect(block.currentAccountID == "acct-a")
        #expect(block.requestedAccountID == "acct-b")

        await manager.finishInteractiveAuthorization(for: "acct-a")
        let switchedOutcome = await manager.switchPurchasingAccount(to: "acct-b")
        guard case .switched(let switchedAccount) = switchedOutcome else {
            Issue.record("Expected switch to succeed once interactive authorization finishes.")
            return
        }
        #expect(switchedAccount.id == "acct-b")

        // In-flight download must NEVER be relabeled to acct-b.
        #expect(await manager.originatingAccountID(for: transferID) == "acct-a")
        #expect(await manager.downloadAttributionLabel(for: transferID, inAuthorizedPrivateView: true) == "Downloading with a•••@example.com")
        #expect(await manager.downloadAttributionLabel(for: transferID, inAuthorizedPrivateView: false) == nil)
        #expect(await manager.contextBinding().activeSigningTeamID == "TEAM123456")
    }

    @Test("P4: Sign-out evicts account-scoped cache while keeping other accounts and signing team intact")
    func signOutEvictsAccountScopedCacheCleanly() async throws {
        let manager = StoreAccountManager(
            initialBrowsingRegionCode: "AE",
            initialSigningTeamID: "TEAMKEEP01",
            initialAccounts: [
                StoreAccount(id: "acct-a", maskedEmail: "a•••@example.com", accountCountryCode: "AE", sessionState: .signedIn, isPurchasingDefault: true),
                StoreAccount(id: "acct-b", maskedEmail: "b•••@example.com", accountCountryCode: "GB", sessionState: .signedIn, isPurchasingDefault: false),
            ]
        )

        try await manager.storeCacheEntry(
            AccountScopedCacheEntry(accountID: "acct-a", cacheKey: "owned-page-1", payloadDigest: "aaa", itemBundleIDs: ["com.example.one"])
        )
        try await manager.storeCacheEntry(
            AccountScopedCacheEntry(accountID: "acct-a", cacheKey: "owned-page-2", payloadDigest: "bbb", itemBundleIDs: ["com.example.two"])
        )
        try await manager.storeCacheEntry(
            AccountScopedCacheEntry(accountID: "acct-b", cacheKey: "owned-page-1", payloadDigest: "ccc", itemBundleIDs: ["com.example.three"])
        )

        let evicted = await manager.signOut(accountID: "acct-a")
        #expect(evicted == 2)
        #expect(await manager.cachedEntries(for: "acct-a").isEmpty)
        #expect(await manager.cachedEntries(for: "acct-b").count == 1)
        #expect(await manager.account(id: "acct-a")?.sessionState == .signedOut)
        #expect(await manager.contextBinding().activeSigningTeamID == "TEAMKEEP01")
        #expect(await manager.contextBinding().browsingRegionCode == "AE")
    }

    @Test("StorefrontCatalog provides 175+ unique Apple App Store regions with ranked ISO-2, English, and Arabic search")
    func storefrontCatalogCoverageAndRankedSearch() {
        let catalog = StorefrontCatalog.appleAppStore
        #expect(catalog.regions.count >= 175)

        let uniqueCodes = Set(catalog.regions.map(\.code))
        #expect(uniqueCodes.count == catalog.regions.count)

        // Exact ISO-2 code ranks #1
        let saByCode = catalog.search("sa")
        #expect(saByCode.first?.code == "SA")
        #expect(saByCode.first?.currencyCode == "SAR")
        #expect(saByCode.first?.flagEmoji == "🇸🇦")

        // Arabic localized name / alias ranks #1
        let saByArabic = catalog.search("السعودية")
        #expect(saByArabic.first?.code == "SA")

        let aeByArabic = catalog.search("الإمارات")
        #expect(aeByArabic.first?.code == "AE")

        let jpByArabic = catalog.search("اليابان")
        #expect(jpByArabic.first?.code == "JP")

        let usByEnglish = catalog.search("United States")
        #expect(usByEnglish.first?.code == "US")
    }
}
