import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaStore

/// Store destination with iOS 27 Liquid Glass toolbar controls, unified glass scope bar,
/// editorial source news hero carousel, region-scoped live App Store search, and AltStore catalogs.
public struct StoreScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL

    @Namespace private var scopeGlassNamespace

    @State private var isRegionPickerPresented: Bool = false
    @State private var isHTTPSImportPresented: Bool = false
    @State private var pendingExternalNewsURL: URL? = nil

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
    }

    private var catalogSearchTaskID: String {
        "\(coordinator.store.searchQuery)|\(coordinator.store.browsingRegionCode)"
    }

    private var orderedScopes: [StoreSectionScope] {
        [StoreSectionScope.discover, .sources, .updates, .owned].filter { coordinator.store.availableScopes.contains($0) }
    }

    public var body: some View {
        @Bindable var store = coordinator.store
        let palette = VelaPalette.resolved(
            for: colorScheme, mode: appearanceMode,
            contrast: colorSchemeContrast, reduceTransparency: reduceTransparency
        )

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                unifiedScopeBar(store: store, palette: palette)
                scopeContent(palette: palette)
            }
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
        .background(palette.groupedBackground.ignoresSafeArea())
        .velaScrollEdgeFade()
        .navigationTitle("Store")
        .navigationSubtitle(coordinator.store.activeRegion.localizedName)
        .velaNavigationBarMinimization()
        .searchable(
            text: $store.searchQuery, placement: .automatic,
            prompt: Text("Search apps, publishers, or bundle IDs", comment: "Search prompt on the Store screen.")
        )
        .toolbar { storeToolbarItems(palette: palette) }
        .task {
            if !coordinator.store.feedsBySourceID.isEmpty && coordinator.store.updateCandidates.isEmpty {
                await coordinator.recomputeSourceUpdates()
            } else {
                coordinator.store.updateAvailableScopes(hasUpdates: !coordinator.library.updateAvailableAppIDs.isEmpty)
            }
        }
        .task(id: catalogSearchTaskID) {
            let trimmed = coordinator.store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { await coordinator.performCatalogSearch(query: ""); return }
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            await coordinator.performCatalogSearch(query: trimmed)
        }
        .onChange(of: coordinator.library.updateAvailableAppIDs.isEmpty) { _, isEmpty in
            coordinator.store.updateAvailableScopes(hasUpdates: !isEmpty)
        }
        .sheet(isPresented: $isRegionPickerPresented) {
            StoreRegionPickerSheet(
                catalog: store.storefrontCatalog,
                selectedRegionCode: store.browsingRegionCode,
                activeAccountCountryCode: store.activePurchasingAccount?.accountCountryCode
            ) { region in selectRegion(region) }
            .velaAppearance(coordinator.appearanceMode)
        }
        .sheet(isPresented: $isHTTPSImportPresented) {
            HTTPSImportSheet(coordinator: coordinator).velaAppearance(coordinator.appearanceMode)
        }
        .confirmationDialog("Open External Link?", item: $pendingExternalNewsURL, titleVisibility: .visible) { url in
            Button("Open in Browser") { openURL(url) }
            Button("Cancel", role: .cancel) {}
        } message: { url in
            let host = "\u{2066}\(url.host(percentEncoded: false) ?? url.absoluteString)\u{2069}"
            Text("This news item links outside Vela to \(host).", comment: "Confirmation message before opening an external HTTPS link from source news.")
        }
    }

    @ToolbarContentBuilder
    private func storeToolbarItems(palette: VelaPalette) -> some ToolbarContent {
        let region = coordinator.store.activeRegion
        let activeAccount = coordinator.store.activePurchasingAccount

        ToolbarItem(placement: .topBarLeading) {
            Button { isRegionPickerPresented = true } label: {
                HStack(spacing: 4) {
                    Text(verbatim: region.flagEmoji).accessibilityHidden(true)
                    LTRIsolatedText(region.code, font: .subheadline.weight(.semibold), isSelectable: false)
                        .foregroundStyle(palette.primaryForeground)
                }
            }
            .accessibilityLabel(Text("Storefront region \(region.englishName), \(region.code)", comment: "VoiceOver label for the storefront region selector button."))
            .accessibilityHint(Text("Changes browsing region without changing your purchasing account country or signing team.", comment: "VoiceOver hint for the storefront region selector."))
        }

        ToolbarItemGroup(placement: .topBarTrailing) {
            if coordinator.activity.activeWorkCount > 0 {
                Button { coordinator.router.activeSheet = .activity(selectedJobID: nil) } label: {
                    Label {
                        Text("Activity (\(coordinator.activity.activeWorkCount))", comment: "Toolbar button opening the Activity queue with active job count.")
                    } icon: { Image(systemName: "arrow.down.circle") }
                }
                .accessibilityLabel(Text("Activity, \(coordinator.activity.activeWorkCount) active", comment: "VoiceOver label for the Activity toolbar button showing active work count."))
            }
            Button { coordinator.router.activeSheet = .storeSources } label: { Image(systemName: "square.stack") }
                .accessibilityLabel(Text("Manage Sources"))
            Button { isHTTPSImportPresented = true } label: { Image(systemName: "link.badge.plus") }
                .accessibilityLabel(Text("Download from HTTPS URL", comment: "VoiceOver label for opening direct HTTPS IPA download sheet."))
        }

        ToolbarSpacer(.fixed, placement: .topBarTrailing)

        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { coordinator.router.activeSheet = .storeAccountPicker } label: {
                Image(systemName: activeAccount == nil ? "person.badge.key" : "person.badge.key.fill")
                    .foregroundStyle(activeAccount == nil ? palette.primaryForeground : palette.brandAccent)
            }
            .accessibilityLabel(storeAccountAccessibilityLabel(activeAccount))
            .accessibilityHint(Text("Opens Store account switcher. Separate from your developer signing team.", comment: "VoiceOver hint for the active purchasing account selector."))
            Button { coordinator.router.activeSheet = .accountAndSettings(initialSection: nil) } label: { Image(systemName: "person.crop.circle") }
                .accessibilityLabel(Text("Account and Settings", comment: "VoiceOver label for the Account avatar toolbar button."))
        }
    }

    private func unifiedScopeBar(store: StoreBrowseState, palette: VelaPalette) -> some View {
        let showsFolders = !store.sourceFolders.isEmpty
            && (store.selectedScope == .discover || store.selectedScope == .sources)

        return ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(orderedScopes) { scope in
                        VelaGlassChipButton(
                            scopeTitle(for: scope), systemImage: scopeSymbol(for: scope),
                            isSelected: store.selectedScope == scope, tint: palette.brandAccent
                        ) { store.selectedScope = scope }
                        .glassEffectID(scope.rawValue, in: scopeGlassNamespace)
                    }

                    if showsFolders {
                        Capsule().fill(palette.hairlineSeparator).frame(width: 1, height: 18)
                            .padding(.horizontal, 2).accessibilityHidden(true)

                        VelaGlassChipButton(
                            "All Sources", systemImage: "folder",
                            isSelected: store.selectedFolderID == nil, tint: palette.brandAccent
                        ) { store.selectedFolderID = nil }
                        .glassEffectID("folder-all", in: scopeGlassNamespace)

                        ForEach(store.sourceFolders) { folder in
                            VelaGlassChipButton(
                                verbatim: folder.name, systemImage: "folder",
                                isSelected: store.selectedFolderID == folder.id, tint: palette.brandAccent
                            ) {
                                store.selectedFolderID = (store.selectedFolderID == folder.id) ? nil : folder.id
                            }
                            .glassEffectID("folder-\(folder.id.uuidString)", in: scopeGlassNamespace)
                        }
                    }
                }
            }
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
    }

    @ViewBuilder
    private func scopeContent(palette: VelaPalette) -> some View {
        switch coordinator.store.selectedScope {
        case .discover: discoverSection(palette: palette)
        case .owned:
            StoreOwnedScopeView(
                account: coordinator.store.activePurchasingAccount,
                browsingRegionCode: coordinator.store.browsingRegionCode,
                palette: palette,
                onOpenAccountPicker: { coordinator.router.activeSheet = .storeAccountPicker },
                onOpenExternalURL: { openURL($0) }
            )
            .padding(.horizontal, 16)
        case .sources:
            StoreSourcesSummaryView(coordinator: coordinator, palette: palette).padding(.horizontal, 16)
        case .updates:
            updatesSection(palette: palette).padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private func discoverSection(palette: VelaPalette) -> some View {
        let query = coordinator.store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let listings = coordinator.store.filteredListings

        if query.isEmpty {
            if !coordinator.store.recentSourceNews.isEmpty {
                StoreNewsHeroCarousel(items: coordinator.store.recentSourceNews, palette: palette) { pendingExternalNewsURL = $0 }
            }
            if listings.isEmpty {
                StoreFirstVisitShowcaseCard(
                    palette: palette,
                    onManageSources: { coordinator.router.activeSheet = .storeSources },
                    onOpenHTTPSImport: { isHTTPSImportPresented = true }
                )
                .padding(.horizontal, 16)
            } else {
                sourceListingsSection(listings, palette: palette).padding(.horizontal, 16)
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                if !listings.isEmpty { sourceListingsSection(listings, palette: palette) }
                appStoreCatalogSection(palette: palette)
            }
            .padding(.horizontal, 16)
        }
    }

    private func sourceListingsSection(
        _ listings: [(source: AltSourceFeed, listing: SourceAppListing)],
        palette: VelaPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("From Your Sources", comment: "Search results section header for matching AltStore source apps.")
                .font(.headline).foregroundStyle(palette.primaryForeground).accessibilityAddTraits(.isHeader)
            StoreListingsGroupCard(
                listings: listings, locale: locale, palette: palette,
                onSelect: { source, listing in
                    coordinator.router.open(.storeListing(sourceID: source.id, bundleIdentifier: listing.bundleIdentifier))
                },
                onOpenExternalURL: { openURL($0) }
            )
        }
    }

    @ViewBuilder
    private func appStoreCatalogSection(palette: VelaPalette) -> some View {
        let regionCode = coordinator.store.browsingRegionCode
        VStack(alignment: .leading, spacing: 10) {
            Text("App Store Catalog (\(regionCode))", comment: "Section header for live App Store catalog search results — variable is 2-letter ISO region code.")
                .font(.headline).foregroundStyle(palette.primaryForeground).accessibilityAddTraits(.isHeader)

            if coordinator.store.isSearchingCatalog {
                VelaGroupedCard {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Searching App Store catalog…", comment: "Loading indicator while fetching live App Store catalog search results.")
                            .font(.subheadline).foregroundStyle(palette.secondaryForeground)
                    }
                }
            } else if let errorText = coordinator.store.catalogSearchError {
                VelaStatusBanner(verbatim: errorText, tone: .attention)
            } else if coordinator.store.catalogResults.isEmpty {
                VelaGroupedCard {
                    Text("No App Store catalog results in \(coordinator.store.activeRegion.englishName).", comment: "Empty state when App Store catalog search returns no results for the active region.")
                        .font(.footnote).foregroundStyle(palette.secondaryForeground)
                }
            } else {
                AppStoreCatalogGroupCard(
                    items: coordinator.store.catalogResults, locale: locale,
                    palette: palette, onOpenExternalURL: { openURL($0) }
                )
            }
        }
    }

    @ViewBuilder
    private func updatesSection(palette: VelaPalette) -> some View {
        let candidates = coordinator.store.updateCandidates
        if candidates.isEmpty {
            VelaEmptyStateView(
                "All Tracked Apps Up to Date", systemImage: "checkmark.circle",
                description: "When a followed source publishes a newer compatible release, it appears here."
            )
            .padding(.top, 20)
        } else {
            StoreUpdateCandidatesGroupCard(
                candidates: candidates,
                iconURLForCandidate: { candidate in
                    coordinator.store.listing(forBundleIdentifier: candidate.bundleIdentifier, preferredSourceID: candidate.sourceID)?.iconURL
                },
                palette: palette,
                onReviewOrigin: { coordinator.router.activeSheet = .storeSources },
                onDownloadUpdate: { startUpdateDownload($0) }
            )
        }
    }

    private func startUpdateDownload(_ candidate: SourceUpdateCandidate) {
        guard let url = candidate.downloadURL else { return }
        Task {
            if let jobID = await coordinator.startLiveDownload(
                appName: candidate.appName, bundleID: candidate.bundleIdentifier, remoteURL: url,
                expectedSHA256: candidate.expectedSHA256, sourceName: candidate.sourceName,
                sourceID: candidate.sourceID, version: candidate.availableVersion,
                expectedTotalBytes: candidate.sizeBytes, appID: candidate.appID
            ) {
                coordinator.router.open(.job(jobID: jobID, accountScope: coordinator.store.activePurchasingAccountID))
            }
        }
    }

    private func selectRegion(_ region: StorefrontRegion) {
        coordinator.store.browsingRegionCode = region.code
        Task { await coordinator.storeAccounts.setBrowsingRegion(region.code) }
    }

    private func storeAccountAccessibilityLabel(_ account: StoreAccount?) -> Text {
        if let account {
            Text("Store Account, \(account.maskedEmail)", comment: "VoiceOver label for the Store Account toolbar button when an Apple Account is active — variable is masked email.")
        } else {
            Text("Store Account", comment: "Label on the Store account switcher when no Apple Account is selected.")
        }
    }

    private func scopeTitle(for scope: StoreSectionScope) -> LocalizedStringResource {
        switch scope { case .discover: "Discover"; case .owned: "Owned"; case .sources: "Sources"; case .updates: "Updates" }
    }

    private func scopeSymbol(for scope: StoreSectionScope) -> String {
        switch scope { case .discover: "sparkles"; case .sources: "square.stack"; case .updates: "arrow.down.circle"; case .owned: "person.crop.circle" }
    }
}
