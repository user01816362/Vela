import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaStore

/// Store destination with immediate region-scoped App Store search, AltStore source catalogs,
/// folder filtering, recent source news, real update diffs, and direct HTTPS IPA downloads.
public struct StoreScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL

    @State private var isRegionPickerPresented: Bool = false
    @State private var isHTTPSImportPresented: Bool = false
    @State private var isNewsExpanded: Bool = false
    @State private var pendingExternalNewsURL: URL? = nil

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
    }

    private var catalogSearchTaskID: String {
        "\(coordinator.store.searchQuery)|\(coordinator.store.browsingRegionCode)"
    }

    public var body: some View {
        @Bindable var store = coordinator.store
        let palette = VelaPalette.resolved(
            for: colorScheme, mode: appearanceMode,
            contrast: colorSchemeContrast, reduceTransparency: reduceTransparency
        )

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                storeContextHeader(palette: palette)
                scopePicker(selectedScope: $store.selectedScope, scopes: store.availableScopes)
                if !store.sourceFolders.isEmpty && (store.selectedScope == .discover || store.selectedScope == .sources) {
                    StoreFolderFilterStrip(
                        folders: store.sourceFolders,
                        selectedFolderID: $store.selectedFolderID,
                        palette: palette
                    )
                }
                scopeContent(palette: palette)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(palette.groupedBackground)
        .navigationTitle("Store")
        .velaNavigationBarMinimization()
        .searchable(
            text: $store.searchQuery,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("Search apps, publishers, or bundle IDs", comment: "Search prompt on the Store screen.")
        )
        .toolbar { storeToolbarItems }
        .task {
            if !coordinator.store.feedsBySourceID.isEmpty && coordinator.store.updateCandidates.isEmpty {
                await coordinator.recomputeSourceUpdates()
            } else {
                coordinator.store.updateAvailableScopes(hasUpdates: !coordinator.library.updateAvailableAppIDs.isEmpty)
            }
        }
        .task(id: catalogSearchTaskID) {
            let trimmed = coordinator.store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                await coordinator.performCatalogSearch(query: "")
                return
            }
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
            HTTPSImportSheet(coordinator: coordinator)
                .velaAppearance(coordinator.appearanceMode)
        }
        .confirmationDialog("Open External Link?", item: $pendingExternalNewsURL, titleVisibility: .visible) { url in
            Button("Open in Browser") { openURL(url) }
            Button("Cancel", role: .cancel) {}
        } message: { url in
            let host = "\u{2066}\(url.host(percentEncoded: false) ?? url.absoluteString)\u{2069}"
            Text(
                "This news item links outside Vela to \(host).",
                comment: "Confirmation message before opening an external HTTPS link from source news."
            )
        }
    }

    @ToolbarContentBuilder
    private var storeToolbarItems: some ToolbarContent {
        if coordinator.activity.activeWorkCount > 0 {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    coordinator.router.activeSheet = .activity(selectedJobID: nil)
                } label: {
                    Label {
                        Text("Activity (\(coordinator.activity.activeWorkCount))", comment: "Toolbar button opening the Activity queue with active job count.")
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                    }
                }
                .accessibilityLabel(Text("Activity, \(coordinator.activity.activeWorkCount) active", comment: "VoiceOver label for the Activity toolbar button showing active work count."))
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { isHTTPSImportPresented = true } label: { Image(systemName: "link.badge.plus") }
                .accessibilityLabel(Text("Download from HTTPS URL", comment: "VoiceOver label for opening direct HTTPS IPA download sheet."))
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { coordinator.router.activeSheet = .accountAndSettings(initialSection: nil) } label: { Image(systemName: "person.crop.circle") }
                .accessibilityLabel(Text("Account and Settings", comment: "VoiceOver label for the Account avatar toolbar button."))
        }
    }

    private func storeContextHeader(palette: VelaPalette) -> some View {
        let region = coordinator.store.activeRegion
        let account = coordinator.store.activePurchasingAccount
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) { regionButton(region: region, palette: palette); accountButton(account: account, palette: palette) }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { regionButton(region: region, palette: palette); accountButton(account: account, palette: palette) }
                    VStack(alignment: .leading, spacing: 10) { regionButton(region: region, palette: palette); accountButton(account: account, palette: palette) }
                }
            }
        }
    }

    private func regionButton(region: StorefrontRegion, palette: VelaPalette) -> some View {
        Button { isRegionPickerPresented = true } label: {
            HStack(spacing: 8) {
                Text(verbatim: region.flagEmoji).accessibilityHidden(true)
                LTRIsolatedText(region.code, font: .subheadline, isSelectable: false).foregroundStyle(palette.primaryForeground)
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(palette.secondaryForeground).accessibilityHidden(true)
            }
            .padding(.horizontal, 12).frame(minWidth: 44, minHeight: 44)
            .background(palette.groupedSurface, in: Capsule(style: .continuous))
            .overlay { Capsule(style: .continuous).strokeBorder(palette.borderColor(for: colorSchemeContrast), lineWidth: palette.borderLineWidth(for: colorSchemeContrast)) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Storefront region \(region.englishName), \(region.code)", comment: "VoiceOver label for the storefront region selector button."))
        .accessibilityHint(Text("Changes browsing region without changing your purchasing account country or signing team.", comment: "VoiceOver hint for the storefront region selector."))
    }

    private func accountButton(account: StoreAccount?, palette: VelaPalette) -> some View {
        Button { coordinator.router.activeSheet = .storeAccountPicker } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.badge.key").font(.subheadline).foregroundStyle(palette.secondaryForeground).accessibilityHidden(true)
                if let account {
                    LTRIsolatedText(account.maskedEmail, font: .subheadline, isSelectable: false, lineLimit: 1).foregroundStyle(palette.primaryForeground)
                } else {
                    Text("Store Account", comment: "Label on the Store account switcher when no Apple Account is selected.").font(.subheadline.weight(.medium)).foregroundStyle(palette.primaryForeground)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).foregroundStyle(palette.tertiaryForeground).accessibilityHidden(true)
            }
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(palette.groupedSurface, in: Capsule(style: .continuous))
            .overlay { Capsule(style: .continuous).strokeBorder(palette.borderColor(for: colorSchemeContrast), lineWidth: palette.borderLineWidth(for: colorSchemeContrast)) }
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Opens Store account switcher. Separate from your developer signing team.", comment: "VoiceOver hint for the active purchasing account selector."))
    }

    private func scopePicker(selectedScope: Binding<StoreSectionScope>, scopes: [StoreSectionScope]) -> some View {
        Picker("Store Section", selection: selectedScope) {
            ForEach(scopes) { scope in Text(scopeTitle(for: scope)).tag(scope) }
        }
        .pickerStyle(.segmented)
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
        case .sources: StoreSourcesSummaryView(coordinator: coordinator, palette: palette)
        case .updates: updatesSection(palette: palette)
        }
    }

    @ViewBuilder
    private func discoverSection(palette: VelaPalette) -> some View {
        let query = coordinator.store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let listings = coordinator.store.filteredListings

        if query.isEmpty {
            if !coordinator.store.recentSourceNews.isEmpty {
                StoreSourceNewsCard(
                    isExpanded: $isNewsExpanded,
                    items: coordinator.store.recentSourceNews,
                    palette: palette,
                    onRequestExternalURL: { pendingExternalNewsURL = $0 }
                )
            }
            if listings.isEmpty {
                VelaEmptyStateView(
                    "No Apps in Sources Yet",
                    systemImage: "square.stack.3d.up",
                    description: "Add an HTTPS AltStore-compatible source to browse releases, search the App Store catalog above, or download directly from an HTTPS URL."
                ) {
                    VStack(spacing: 10) {
                        Button("Manage Sources") { coordinator.router.activeSheet = .storeSources }.buttonStyle(.borderedProminent)
                        Button("Download from HTTPS URL") { isHTTPSImportPresented = true }.buttonStyle(.bordered)
                    }
                }
                .padding(.top, 16)
            } else {
                sourceListingsList(listings, palette: palette)
            }
        } else {
            if !listings.isEmpty {
                Text("From Your Sources", comment: "Search results section header for matching AltStore source apps.")
                    .font(.headline).foregroundStyle(palette.primaryForeground).accessibilityAddTraits(.isHeader)
                sourceListingsList(listings, palette: palette)
            }
            appStoreCatalogSection(palette: palette)
        }
    }

    private func sourceListingsList(
        _ listings: [(source: AltSourceFeed, listing: SourceAppListing)],
        palette: VelaPalette
    ) -> some View {
        ForEach(listings, id: \.listing.id) { pair in
            StoreListingRowCard(
                feed: pair.source, listing: pair.listing, locale: locale, palette: palette,
                onSelect: { coordinator.router.open(.storeListing(sourceID: pair.source.id, bundleIdentifier: pair.listing.bundleIdentifier)) },
                onOpenExternalURL: { openURL($0) }
            )
        }
    }

    @ViewBuilder
    private func appStoreCatalogSection(palette: VelaPalette) -> some View {
        let regionCode = coordinator.store.browsingRegionCode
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
            ForEach(coordinator.store.catalogResults) { item in
                AppStoreCatalogRowCard(item: item, locale: locale, palette: palette, onOpenExternalURL: { openURL($0) })
            }
        }
    }

    @ViewBuilder
    private func updatesSection(palette: VelaPalette) -> some View {
        let candidates = coordinator.store.updateCandidates
        if candidates.isEmpty {
            VelaEmptyStateView(
                "All Tracked Apps Up to Date",
                systemImage: "checkmark.circle",
                description: "When a followed source publishes a newer compatible release, it appears here."
            )
            .padding(.top, 20)
        } else {
            ForEach(candidates) { candidate in
                let matched = coordinator.store.listing(forBundleIdentifier: candidate.bundleIdentifier, preferredSourceID: candidate.sourceID)
                StoreUpdateCandidateCard(
                    candidate: candidate, iconURL: matched?.iconURL, palette: palette,
                    onReviewOrigin: { coordinator.router.activeSheet = .storeSources },
                    onDownloadUpdate: { startUpdateDownload(candidate) }
                )
            }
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

    private func scopeTitle(for scope: StoreSectionScope) -> LocalizedStringResource {
        switch scope {
        case .discover: "Discover"
        case .owned: "Owned"
        case .sources: "Sources"
        case .updates: "Updates"
        }
    }
}
