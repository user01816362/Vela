import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaStore

/// Groups AltStore source app listings inside a single calm surface with inset dividers
/// aligned to the text edge (App Store / `ipadn` pattern, zero per-row box borders).
struct StoreListingsGroupCard: View {
    let listings: [(source: AltSourceFeed, listing: SourceAppListing)]
    let locale: Locale
    let palette: VelaPalette
    let onSelect: @MainActor (AltSourceFeed, SourceAppListing) -> Void
    let onOpenExternalURL: @MainActor (URL) -> Void

    var body: some View {
        VelaGroupedCard(cornerRadius: 20, padding: 0) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(listings.enumerated()), id: \.element.listing.id) { index, pair in
                    if index > 0 { Divider().padding(.leading, 84) }
                    StoreListingRow(
                        feed: pair.source,
                        listing: pair.listing,
                        locale: locale,
                        palette: palette,
                        onSelect: { onSelect(pair.source, pair.listing) },
                        onOpenExternalURL: onOpenExternalURL
                    )
                }
            }
        }
    }
}

/// Icon-first AltStore source app row with real remote artwork, developer, compact
/// version/size metadata, and an honest right-aligned capsule pill action.
struct StoreListingRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) { identityButton; actionPill }
            } else {
                HStack(alignment: .center, spacing: 12) { identityButton; Spacer(minLength: 6); actionPill }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var identityButton: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 12) {
                StoreRemoteAppIconBadge(
                    appName: listing.name,
                    iconURL: listing.iconURL,
                    artworkColor: listing.tintColorHex.flatMap(VelaRGBColor.init(hex:)),
                    size: .row
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: listing.name)
                        .font(.headline).foregroundStyle(palette.primaryForeground)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: listing.developerName)
                        .font(.subheadline).foregroundStyle(palette.secondaryForeground)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    metadataLine
                }
                .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var metadataLine: some View {
        HStack(spacing: 5) {
            if let latest = latestVersion {
                LTRIsolatedText("v\(latest.version)", font: .caption, isSelectable: false)
                    .foregroundStyle(palette.tertiaryForeground)
                if let size = latest.size, size > 0 {
                    Text(verbatim: "·").font(.caption).foregroundStyle(palette.tertiaryForeground).accessibilityHidden(true)
                    Text(size.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
                        .font(.caption.monospacedDigit()).foregroundStyle(palette.tertiaryForeground)
                }
                Text(verbatim: "·").font(.caption).foregroundStyle(palette.tertiaryForeground).accessibilityHidden(true)
            }
            LTRIsolatedText(listing.sourceDomain, font: .caption, isSelectable: false, lineLimit: 1)
                .foregroundStyle(palette.tertiaryForeground)
        }
    }

    @ViewBuilder
    private var actionPill: some View {
        switch resolvedRoute {
        case .handoffToAppStore(let url, _, _, _):
            StoreCompactPillButton("App Store", accessibilityLabel: "Open \(listing.name) in App Store", tint: palette.brandAccent, palette: palette) {
                onOpenExternalURL(url)
            }
        case .handoffToTestFlight(let url, _, _, _):
            StoreCompactPillButton("TestFlight", accessibilityLabel: "Open \(listing.name) in TestFlight", tint: palette.brandAccent, palette: palette) {
                onOpenExternalURL(url)
            }
        case .directAuthorizedDownload:
            StoreCompactPillButton("Get", accessibilityLabel: "Get \(listing.name)", tint: palette.brandAccent, palette: palette, action: onSelect)
        case .blocked, .none:
            StoreCompactPillButton("Review", tint: palette.brandAccent, palette: palette, action: onSelect)
        }
    }
}

/// Groups live region-scoped Apple App Store catalog results in one clean surface
/// with inset dividers aligned to the title edge and honest App Store handoff pills.
struct AppStoreCatalogGroupCard: View {
    let items: [AppStoreCatalogItem]
    let locale: Locale
    let palette: VelaPalette
    let onOpenExternalURL: @MainActor (URL) -> Void

    var body: some View {
        VelaGroupedCard(cornerRadius: 20, padding: 0) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().padding(.leading, 84) }
                    AppStoreCatalogRow(item: item, locale: locale, palette: palette, onOpenExternalURL: onOpenExternalURL)
                }
            }
        }
    }
}

/// Single App Store catalog search result row with artwork, rating, genre, price,
/// honest "App Store" handoff capsule pill, and optional inline screenshot preview.
struct AppStoreCatalogRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showScreenshots: Bool = false

    let item: AppStoreCatalogItem
    let locale: Locale
    let palette: VelaPalette
    let onOpenExternalURL: @MainActor (URL) -> Void

    private var route: AcquisitionRouteDecision { item.resolveAcquisitionRoute() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) { identityContent; handoffPill }
            } else {
                HStack(alignment: .center, spacing: 12) { identityContent; Spacer(minLength: 6); handoffPill }
            }

            if !item.allScreenshotURLs.isEmpty {
                Button { showScreenshots.toggle() } label: {
                    Label(showScreenshots ? "Hide Screenshots" : "Screenshots", systemImage: showScreenshots ? "chevron.up" : "photo.on.rectangle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.brandAccent)
                        .frame(minHeight: 32)
                }
                .buttonStyle(.plain)
                .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : 68)
            }

            if showScreenshots, !item.allScreenshotURLs.isEmpty {
                ScreenshotGallerySection(urls: item.allScreenshotURLs, showsHeading: false)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var identityContent: some View {
        HStack(alignment: .center, spacing: 12) {
            StoreRemoteAppIconBadge(appName: item.name, iconURL: item.artworkURL, size: .row)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name)
                    .font(.headline).foregroundStyle(palette.primaryForeground)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: item.developerName)
                    .font(.subheadline).foregroundStyle(palette.secondaryForeground)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                catalogMetadataLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var catalogMetadataLine: some View {
        HStack(spacing: 5) {
            if let rating = item.averageUserRating, rating > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(palette.attentionForeground).accessibilityHidden(true)
                    Text(rating, format: .number.precision(.fractionLength(1))).font(.caption.monospacedDigit()).foregroundStyle(palette.secondaryForeground)
                }
            }
            if let genre = item.primaryGenre, !genre.isEmpty {
                if (item.averageUserRating ?? 0) > 0 {
                    Text(verbatim: "·").font(.caption).foregroundStyle(palette.tertiaryForeground).accessibilityHidden(true)
                }
                Text(verbatim: genre).font(.caption).foregroundStyle(palette.tertiaryForeground).lineLimit(1)
            }
            if let price = item.formattedPrice, !price.isEmpty {
                Text(verbatim: "·").font(.caption).foregroundStyle(palette.tertiaryForeground).accessibilityHidden(true)
                Text(verbatim: price).font(.caption.weight(.medium)).foregroundStyle(palette.secondaryForeground)
            } else if let size = item.fileSizeBytes, size > 0 {
                Text(verbatim: "·").font(.caption).foregroundStyle(palette.tertiaryForeground).accessibilityHidden(true)
                Text(size.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
                    .font(.caption.monospacedDigit()).foregroundStyle(palette.tertiaryForeground)
            }
        }
    }

    @ViewBuilder
    private var handoffPill: some View {
        if case .handoffToAppStore(let url, _, _, _) = route {
            StoreCompactPillButton("App Store", accessibilityLabel: "Open \(item.name) in App Store", tint: palette.brandAccent, palette: palette) {
                onOpenExternalURL(url)
            }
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
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Active Purchasing Account", comment: "Header for active Apple Account in Owned Store scope.")
                            .font(.headline).foregroundStyle(palette.primaryForeground)
                        Spacer()
                        VelaStatusTag(sessionStatusLabel(for: account.sessionState), tone: account.sessionState == .signedIn ? .positive : .attention)
                    }
                    AdaptiveDetailRow("Account", technicalValue: account.maskedEmail)
                    AdaptiveDetailRow("Account Country", technicalValue: account.accountCountryCode)
                    AdaptiveDetailRow("Browsing Region", technicalValue: browsingRegionCode)
                    Text(
                        "App Store and TestFlight binaries protected by FairPlay encryption cannot be downloaded or re-signed inside Vela. Authorized handoffs open directly in the App Store or TestFlight.",
                        comment: "Honest explanation of FairPlay and Apple Account retrieval boundaries in the Owned tab."
                    )
                    .font(.footnote).foregroundStyle(palette.secondaryForeground)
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
                    .buttonStyle(.glassProminent)
            }
            .padding(.top, 20)
        }
    }

    @ViewBuilder
    private var handoffButtons: some View {
        Button("Open in App Store") {
            if let url = URL(string: "https://apps.apple.com") { onOpenExternalURL(url) }
        }
        .buttonStyle(.glass).frame(minHeight: 44)
        Button("Open in TestFlight") {
            if let url = URL(string: "https://testflight.apple.com") { onOpenExternalURL(url) }
        }
        .buttonStyle(.glass).frame(minHeight: 44)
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

/// Groups available Store source updates in one calm card with inset dividers.
struct StoreUpdateCandidatesGroupCard: View {
    let candidates: [SourceUpdateCandidate]
    let iconURLForCandidate: @MainActor (SourceUpdateCandidate) -> URL?
    let palette: VelaPalette
    let onReviewOrigin: @MainActor () -> Void
    let onDownloadUpdate: @MainActor (SourceUpdateCandidate) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Latest Updates", comment: "Section heading above available updates from followed Store sources.")
                .font(.headline).foregroundStyle(palette.primaryForeground).accessibilityAddTraits(.isHeader)
            VelaGroupedCard(cornerRadius: 20, padding: 0) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                        if index > 0 { Divider().padding(.leading, 84) }
                        StoreUpdateCandidateRow(
                            candidate: candidate, iconURL: iconURLForCandidate(candidate), palette: palette,
                            onReviewOrigin: onReviewOrigin, onDownloadUpdate: { onDownloadUpdate(candidate) }
                        )
                    }
                }
            }
        }
    }
}
