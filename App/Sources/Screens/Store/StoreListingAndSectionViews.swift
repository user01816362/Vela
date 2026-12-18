import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaStore

/// Renders a single AltStore source app listing with remote icon, publisher, domain,
/// version metadata, and an honest action resolved through `AcquisitionRouteResolver`.
struct StoreListingRowCard: View {
    let feed: AltSourceFeed
    let listing: SourceAppListing
    let locale: Locale
    let palette: VelaPalette
    let onSelect: @MainActor () -> Void
    let onOpenExternalURL: @MainActor (URL) -> Void

    private var latestVersion: SourceVersionEntry? { listing.versions.first }

    private var resolvedRoute: AcquisitionRouteDecision? {
        guard let latest = latestVersion, let downloadURL = latest.downloadURL else { return nil }
        let candidate = AcquisitionCandidate(
            bundleIdentifier: listing.bundleIdentifier,
            displayName: listing.name,
            version: AppVersionDescriptor(
                marketingVersion: latest.version, buildNumber: latest.buildVersion,
                minimumOSVersion: latest.minOSVersion, sizeBytes: latest.size,
                sha256Digest: latest.sha256, releaseChannel: latest.channel
            ),
            sourceKind: .altSourceHTTPS(
                downloadURL: downloadURL, expectedSHA256: latest.sha256, sourceDomain: listing.sourceDomain
            )
        )
        return AcquisitionRouteResolver.resolve(candidate)
    }

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    StoreRemoteAppIconBadge(
                        appName: listing.name,
                        iconURL: listing.iconURL,
                        artworkColor: listing.tintColorHex.flatMap(VelaRGBColor.init(hex:)),
                        size: .row
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: listing.name)
                            .font(.headline)
                            .foregroundStyle(palette.primaryForeground)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: listing.developerName)
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryForeground)
                        LTRIsolatedText(listing.sourceDomain, font: .caption, isSelectable: false)
                            .foregroundStyle(palette.tertiaryForeground)
                    }
                    Spacer(minLength: 8)
                    actionButton
                }
                if let latest = latestVersion {
                    metadataFooter(latest)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch resolvedRoute {
        case .handoffToAppStore(let url, _, _, _):
            Button("Open in App Store") { onOpenExternalURL(url) }
                .buttonStyle(.bordered).frame(minHeight: 44)
        case .handoffToTestFlight(let url, _, _, _):
            Button("Open in TestFlight") { onOpenExternalURL(url) }
                .buttonStyle(.bordered).frame(minHeight: 44)
        case .directAuthorizedDownload, .blocked, .none:
            Button("Review") { onSelect() }
                .buttonStyle(.bordered).frame(minHeight: 44)
        }
    }

    private func metadataFooter(_ version: SourceVersionEntry) -> some View {
        HStack(spacing: 12) {
            LTRIsolatedText("v\(version.displayVersionWithBuild)", font: .caption, isSelectable: false)
                .foregroundStyle(palette.secondaryForeground)
            if let size = version.size, size > 0 {
                Text(size.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryForeground)
            }
            if let minOS = version.minOSVersion, !minOS.isEmpty {
                LTRIsolatedText("iOS \(minOS)+", font: .caption, isSelectable: false)
                    .foregroundStyle(palette.tertiaryForeground)
            }
        }
    }
}

/// Renders a region-scoped Apple App Store catalog search result with artwork, rating,
/// genre, price, optional screenshot preview, and an honest "Open in App Store" handoff.
struct AppStoreCatalogRowCard: View {
    @State private var showScreenshots: Bool = false

    let item: AppStoreCatalogItem
    let locale: Locale
    let palette: VelaPalette
    let onOpenExternalURL: @MainActor (URL) -> Void

    private var route: AcquisitionRouteDecision { item.resolveAcquisitionRoute() }

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    StoreRemoteAppIconBadge(appName: item.name, iconURL: item.artworkURL, size: .row)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.name)
                            .font(.headline)
                            .foregroundStyle(palette.primaryForeground)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: item.developerName)
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryForeground)
                        catalogBadges
                    }
                    Spacer(minLength: 8)
                }

                HStack(spacing: 12) {
                    LTRIsolatedText("v\(item.version)", font: .caption, isSelectable: false)
                        .foregroundStyle(palette.secondaryForeground)
                    if let size = item.fileSizeBytes, size > 0 {
                        Text(size.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryForeground)
                    }
                    if let price = item.formattedPrice, !price.isEmpty {
                        Text(verbatim: price)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(palette.primaryForeground)
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { actionRow }
                    VStack(alignment: .leading, spacing: 8) { actionRow }
                }

                if showScreenshots, !item.allScreenshotURLs.isEmpty {
                    ScreenshotGallerySection(urls: item.allScreenshotURLs, showsHeading: false)
                }
            }
        }
    }

    private var catalogBadges: some View {
        HStack(spacing: 8) {
            if let genre = item.primaryGenre, !genre.isEmpty {
                Text(verbatim: genre)
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryForeground)
            }
            if let rating = item.averageUserRating, rating > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(palette.attentionForeground)
                        .accessibilityHidden(true)
                    Text(rating, format: .number.precision(.fractionLength(1)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryForeground)
                }
            }
        }
    }

    @ViewBuilder
    private var actionRow: some View {
        if case .handoffToAppStore(let url, _, _, _) = route {
            Button("Open in App Store") { onOpenExternalURL(url) }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
        }
        if !item.allScreenshotURLs.isEmpty {
            Button(showScreenshots ? "Hide Screenshots" : "Screenshots") {
                showScreenshots.toggle()
            }
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
        }
    }
}

/// Owned scope showing active Apple Account status and honest App Store / TestFlight handoffs.
struct StoreOwnedScopeView: View {
    let account: StoreAccount?
    let browsingRegionCode: String
    let palette: VelaPalette
    let onOpenAccountPicker: @MainActor () -> Void
    let onOpenExternalURL: @MainActor (URL) -> Void

    var body: some View {
        if let account {
            VelaGroupedCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Active Purchasing Account", comment: "Header for active Apple Account in Owned Store scope.")
                            .font(.headline)
                            .foregroundStyle(palette.primaryForeground)
                        Spacer()
                        VelaStatusTag(
                            sessionStatusLabel(for: account.sessionState),
                            tone: account.sessionState == .signedIn ? .positive : .attention
                        )
                    }
                    AdaptiveDetailRow("Account", technicalValue: account.maskedEmail)
                    AdaptiveDetailRow("Account Country", technicalValue: account.accountCountryCode)
                    AdaptiveDetailRow("Browsing Region", technicalValue: browsingRegionCode)
                    Text(
                        "App Store and TestFlight binaries protected by FairPlay encryption cannot be downloaded or re-signed inside Vela. Authorized handoffs open directly in the App Store or TestFlight.",
                        comment: "Honest explanation of FairPlay and Apple Account retrieval boundaries in the Owned tab."
                    )
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { handoffButtons }
                        VStack(alignment: .leading, spacing: 8) { handoffButtons }
                    }
                }
            }
        } else {
            VelaEmptyStateView(
                "No Purchasing Account Selected",
                systemImage: "person.crop.circle.badge.questionmark",
                description: "Sign in or choose a Store account to view account status. Store accounts remain completely separate from your developer signing team."
            ) {
                Button("Choose Store Account") { onOpenAccountPicker() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 20)
        }
    }

    @ViewBuilder
    private var handoffButtons: some View {
        Button("Open in App Store") {
            if let url = URL(string: "https://apps.apple.com") { onOpenExternalURL(url) }
        }
        .buttonStyle(.bordered).frame(minHeight: 44)
        Button("Open in TestFlight") {
            if let url = URL(string: "https://testflight.apple.com") { onOpenExternalURL(url) }
        }
        .buttonStyle(.bordered).frame(minHeight: 44)
    }

    private func sessionStatusLabel(for state: SessionState) -> LocalizedStringResource {
        switch state {
        case .signedIn: "Signed In"
        case .needs2FA: "2FA Required"
        case .needsReauth: "Reauthentication Required"
        case .signedOut: "Signed Out"
        }
    }
}

/// Sources scope summary showing batch refresh warnings, pending domain review, and source timestamps.
struct StoreSourcesSummaryView: View {
    let coordinator: VelaAppCoordinator
    let palette: VelaPalette

    var body: some View {
        let visibleSources = coordinator.store.filteredRegisteredSources
        VStack(alignment: .leading, spacing: 12) {
            if let batch = coordinator.store.lastBatchRefreshResult, batch.failedCount > 0 {
                VelaStatusBanner(
                    verbatim: batch.summaryText,
                    message: "Previously saved catalogs remain available.",
                    tone: .attention, actionTitle: "Review Sources"
                ) { coordinator.router.activeSheet = .storeSources }
            }

            if let domainChange = coordinator.store.pendingDomainChange {
                let oldDomain = "\u{2066}\(domainChange.oldDomain)\u{2069}"
                let newDomain = "\u{2066}\(domainChange.newDomain)\u{2069}"
                VelaStatusBanner(
                    "Source domain changed",
                    message: "Review origin changes from \(oldDomain) to \(newDomain) before trusting updates.",
                    tone: .critical, actionTitle: "Compare Domains"
                ) { coordinator.router.activeSheet = .storeSources }
            }

            VelaGroupedCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Registered Sources", comment: "Header for registered AltStore-compatible sources on Store screen.")
                            .font(.headline)
                            .foregroundStyle(palette.primaryForeground)
                        Spacer()
                        Button("Manage Sources") { coordinator.router.activeSheet = .storeSources }
                            .font(.subheadline.weight(.semibold))
                    }
                    if visibleSources.isEmpty {
                        Text(
                            "No HTTPS sources added yet. Add a compatible AltStore JSON feed to browse releases and version histories.",
                            comment: "Empty description when no third-party sources are registered."
                        )
                        .font(.footnote).foregroundStyle(palette.secondaryForeground)
                    } else {
                        ForEach(visibleSources) { source in
                            let feed = coordinator.store.feedsBySourceID[source.id]
                            AdaptiveDetailRow(verbatim: source.displayName, subtitle: "\u{2066}\(source.domain)\u{2069}") {
                                if let refreshed = feed?.lastSuccessfulRefreshAt {
                                    Text(refreshed, format: .dateTime.month().day().hour().minute())
                                        .font(.caption).foregroundStyle(palette.secondaryForeground)
                                } else {
                                    Text("Not refreshed", comment: "Status when a source has not been refreshed yet.")
                                        .font(.caption).foregroundStyle(palette.tertiaryForeground)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
