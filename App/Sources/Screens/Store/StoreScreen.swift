import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaStore

/// Store destination with immediate search, visible storefront region and purchasing
/// account controls, local Discover/Owned/Sources/Updates scopes, and honest handoffs.
public struct StoreScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL

    @State private var isRegionPickerPresented: Bool = false

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        @Bindable var store = coordinator.store
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                storeContextHeader(palette: palette)
                scopePicker(selectedScope: $store.selectedScope, scopes: store.availableScopes)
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
            prompt: Text(
                "Search apps, publishers, or bundle IDs",
                comment: "Search prompt on the Store screen."
            )
        )
        .toolbar {
            storeToolbarItems
        }
        .task {
            coordinator.store.updateAvailableScopes(
                hasUpdates: !coordinator.library.updateAvailableAppIDs.isEmpty
            )
        }
        .onChange(of: coordinator.library.updateAvailableAppIDs.isEmpty) { _, isEmpty in
            coordinator.store.updateAvailableScopes(hasUpdates: !isEmpty)
        }
        .sheet(isPresented: $isRegionPickerPresented) {
            StoreRegionPickerSheet(
                catalog: store.storefrontCatalog,
                selectedRegionCode: store.browsingRegionCode,
                activeAccountCountryCode: store.activePurchasingAccount?.accountCountryCode
            ) { region in
                selectRegion(region)
            }
            .velaAppearance(coordinator.appearanceMode)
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
                        Text(
                            "Activity (\(coordinator.activity.activeWorkCount))",
                            comment: "Toolbar button opening the Activity queue with active job count."
                        )
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                    }
                }
                .accessibilityLabel(
                    Text(
                        "Activity, \(coordinator.activity.activeWorkCount) active",
                        comment: "VoiceOver label for the Activity toolbar button showing active work count."
                    )
                )
            }
        }

        ToolbarItem(placement: .topBarTrailing) {
            Button {
                coordinator.router.activeSheet = .accountAndSettings(initialSection: nil)
            } label: {
                Image(systemName: "person.crop.circle")
            }
            .accessibilityLabel(
                Text(
                    "Account and Settings",
                    comment: "VoiceOver label for the Account avatar toolbar button."
                )
            )
        }
    }

    private func storeContextHeader(palette: VelaPalette) -> some View {
        let region = coordinator.store.activeRegion
        let account = coordinator.store.activePurchasingAccount

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    regionButton(region: region, palette: palette)
                    accountButton(account: account, palette: palette)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        regionButton(region: region, palette: palette)
                        accountButton(account: account, palette: palette)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        regionButton(region: region, palette: palette)
                        accountButton(account: account, palette: palette)
                    }
                }
            }
        }
    }

    private func regionButton(region: StorefrontRegion, palette: VelaPalette) -> some View {
        Button {
            isRegionPickerPresented = true
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: region.flagEmoji)
                    .accessibilityHidden(true)
                LTRIsolatedText(region.code, font: .subheadline, isSelectable: false)
                    .foregroundStyle(palette.primaryForeground)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.secondaryForeground)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(minWidth: 44, minHeight: 44)
            .background(palette.groupedSurface, in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous).strokeBorder(
                    palette.borderColor(for: colorSchemeContrast),
                    lineWidth: palette.borderLineWidth(for: colorSchemeContrast)
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            Text(
                "Storefront region \(region.englishName), \(region.code)",
                comment: "VoiceOver label for the storefront region selector button."
            )
        )
        .accessibilityHint(
            Text(
                "Changes browsing region without changing your purchasing account country or signing team.",
                comment: "VoiceOver hint for the storefront region selector."
            )
        )
    }

    private func accountButton(account: StoreAccount?, palette: VelaPalette) -> some View {
        Button {
            coordinator.router.activeSheet = .storeAccountPicker
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.badge.key")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryForeground)
                    .accessibilityHidden(true)

                if let account {
                    LTRIsolatedText(account.maskedEmail, font: .subheadline, isSelectable: false, lineLimit: 1)
                        .foregroundStyle(palette.primaryForeground)
                } else {
                    Text(
                        "Store Account",
                        comment: "Label on the Store account switcher when no Apple Account is selected."
                    )
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.primaryForeground)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.tertiaryForeground)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(palette.groupedSurface, in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous).strokeBorder(
                    palette.borderColor(for: colorSchemeContrast),
                    lineWidth: palette.borderLineWidth(for: colorSchemeContrast)
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint(
            Text(
                "Opens Store account switcher. Separate from your developer signing team.",
                comment: "VoiceOver hint for the active purchasing account selector."
            )
        )
    }

    private func scopePicker(
        selectedScope: Binding<StoreSectionScope>,
        scopes: [StoreSectionScope]
    ) -> some View {
        Picker("Store Section", selection: selectedScope) {
            ForEach(scopes) { scope in
                Text(scopeTitle(for: scope)).tag(scope)
            }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private func scopeContent(palette: VelaPalette) -> some View {
        switch coordinator.store.selectedScope {
        case .discover:
            discoverSection(palette: palette)
        case .owned:
            StoreOwnedScopeView(
                account: coordinator.store.activePurchasingAccount,
                browsingRegionCode: coordinator.store.browsingRegionCode,
                palette: palette,
                onOpenAccountPicker: { coordinator.router.activeSheet = .storeAccountPicker },
                onOpenExternalURL: { openURL($0) }
            )
        case .sources:
            StoreSourcesSummaryView(coordinator: coordinator, palette: palette)
        case .updates:
            updatesSection(palette: palette)
        }
    }

    @ViewBuilder
    private func discoverSection(palette: VelaPalette) -> some View {
        let listings = coordinator.store.filteredListings
        if listings.isEmpty {
            VelaEmptyStateView(
                coordinator.store.searchQuery.isEmpty ? "No Apps in Sources Yet" : "No matching apps",
                systemImage: "square.stack.3d.up",
                description: coordinator.store.searchQuery.isEmpty
                    ? "Add an HTTPS AltStore-compatible source to browse and install apps, or review official App Store handoffs."
                    : "Try a different app name, publisher, or bundle identifier within this scope."
            ) {
                Button("Manage Sources") {
                    coordinator.router.activeSheet = .storeSources
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 24)
        } else {
            ForEach(listings, id: \.listing.id) { pair in
                StoreListingRowCard(
                    feed: pair.source,
                    listing: pair.listing,
                    locale: locale,
                    palette: palette,
                    onSelect: {
                        coordinator.router.open(
                            .storeListing(
                                sourceID: pair.source.id,
                                bundleIdentifier: pair.listing.bundleIdentifier
                            )
                        )
                    },
                    onOpenExternalURL: { openURL($0) }
                )
            }
        }
    }

    @ViewBuilder
    private func updatesSection(palette: VelaPalette) -> some View {
        let updatableIDs = coordinator.library.updateAvailableAppIDs
        let updatableApps = coordinator.library.records.filter { updatableIDs.contains($0.id) && !$0.isHidden }
        if updatableApps.isEmpty {
            VelaEmptyStateView(
                "All Tracked Apps Up to Date",
                systemImage: "checkmark.circle",
                description: "When a followed source publishes a newer compatible release, it appears here."
            )
            .padding(.top, 20)
        } else {
            ForEach(updatableApps) { app in
                VelaGroupedCard {
                    HStack(spacing: 12) {
                        VelaAppIconBadge(appName: app.displayName, size: .row)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: app.displayName)
                                .font(.headline)
                                .foregroundStyle(palette.primaryForeground)
                            LTRIsolatedText(app.bundleIdentifier, font: .caption, isSelectable: false)
                                .foregroundStyle(palette.secondaryForeground)
                        }
                        Spacer()
                        Button("Review") {
                            coordinator.router.open(.libraryApp(appID: app.id))
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                    }
                }
            }
        }
    }

    private func selectRegion(_ region: StorefrontRegion) {
        coordinator.store.browsingRegionCode = region.code
        Task {
            await coordinator.storeAccounts.setBrowsingRegion(region.code)
        }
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
