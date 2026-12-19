import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaStore

/// Horizontal paging editorial carousel showcasing recent news from followed AltStore sources.
struct StoreNewsHeroCarousel: View {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let items: [(source: AltSourceFeed, entry: SourceNewsEntry)]
    let palette: VelaPalette
    let onRequestExternalURL: @MainActor (URL) -> Void

    private var featuredSlice: [(key: String, source: AltSourceFeed, entry: SourceNewsEntry)] {
        items.prefix(8).map { (key: "\($0.source.id)::\($0.entry.id)", source: $0.source, entry: $0.entry) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(
                "Recent Source News",
                comment: "Section heading above the editorial horizontal carousel of subscribed source news."
            )
            .font(.headline)
            .foregroundStyle(palette.primaryForeground)
            .padding(.horizontal, 16)
            .accessibilityAddTraits(.isHeader)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(featuredSlice, id: \.key) { item in
                        newsHeroCard(source: item.source, entry: item.entry)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 16, for: .scrollContent)
        }
    }

    private func newsHeroCard(source: AltSourceFeed, entry: SourceNewsEntry) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let accent = resolvedHeroColor(source: source, entry: entry)
        let matchedApp = entry.appID.flatMap { appID in
            source.apps.first { $0.bundleIdentifier == appID }
        }
        let externalURL = entry.url.flatMap { try? EndpointValidator.validateExternalHTTPS($0).url }
        let borderOpacity: Double = colorSchemeContrast == .increased ? 0.55 : 0.16

        return ZStack(alignment: .bottomLeading) {
            heroBackdrop(accent: accent)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(verbatim: source.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.white.opacity(0.88))
                                .lineLimit(1)
                            if let date = entry.dateString, !date.isEmpty {
                                Text(verbatim: "·")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.white.opacity(0.64))
                                    .accessibilityHidden(true)
                                LTRIsolatedText(date, font: .caption.weight(.semibold), isSelectable: false)
                                    .foregroundStyle(Color.white.opacity(0.82))
                            }
                        }

                        Text(verbatim: entry.title)
                            .font(.title3.bold())
                            .foregroundStyle(Color.white)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 4)

                    if let iconURL = matchedApp?.iconURL ?? source.iconURL {
                        StoreRemoteAppIconBadge(
                            appName: matchedApp?.name ?? source.name,
                            iconURL: iconURL,
                            artworkColor: matchedApp?.tintColorHex.flatMap(VelaRGBColor.init(hex:)),
                            size: .row
                        )
                        .scaleEffect(0.72, anchor: .topTrailing)
                        .frame(width: 40, height: 40, alignment: .topTrailing)
                        .accessibilityHidden(true)
                    }
                }

                if !entry.caption.isEmpty {
                    Text(verbatim: entry.caption)
                        .font(.subheadline)
                        .foregroundStyle(Color.white.opacity(0.86))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                if let externalURL {
                    Button {
                        onRequestExternalURL(externalURL)
                    } label: {
                        HStack(spacing: 5) {
                            Text("Open Link")
                            Image(systemName: "arrow.up.right")
                                .font(.caption2.weight(.bold))
                                .accessibilityHidden(true)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 30)
                        .background {
                            if reduceTransparency {
                                Capsule(style: .continuous).fill(Color.black.opacity(0.48))
                            }
                        }
                        .glassEffect(reduceTransparency ? .identity : .clear.interactive(), in: .capsule)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(18)
        }
        .frame(width: 300)
        .frame(minHeight: 168, alignment: .bottomLeading)
        .clipShape(cardShape)
        .overlay {
            cardShape.strokeBorder(
                Color.white.opacity(borderOpacity),
                lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.5
            )
        }
    }

    private func heroBackdrop(accent: Color) -> some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: accent.opacity(0.92), location: 0.0),
                    .init(color: accent.opacity(0.68), location: 0.48),
                    .init(color: Color(.sRGB, red: 0.07, green: 0.09, blue: 0.14, opacity: 1.0), location: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [Color.white.opacity(0.22), .clear],
                center: .topTrailing,
                startRadius: 8,
                endRadius: 190
            )

            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.10), location: 0.0),
                    .init(color: Color.black.opacity(0.32), location: 0.52),
                    .init(color: Color.black.opacity(0.64), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func resolvedHeroColor(source: AltSourceFeed, entry: SourceNewsEntry) -> Color {
        if let appID = entry.appID,
           let hex = source.apps.first(where: { $0.bundleIdentifier == appID })?.tintColorHex,
           let rgb = VelaRGBColor(hex: hex) {
            return rgb.swiftUIColor
        }
        if let hex = source.apps.compactMap(\.tintColorHex).first,
           let rgb = VelaRGBColor(hex: hex) {
            return rgb.swiftUIColor
        }
        return palette.brandAccent
    }
}

/// Welcoming first-visit Store launch card shown when no AltStore sources are subscribed yet.
struct StoreFirstVisitShowcaseCard: View {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @ScaledMetric(relativeTo: .title) private var iconBadgeSize: CGFloat = 60

    let palette: VelaPalette
    let onManageSources: @MainActor () -> Void
    let onOpenHTTPSImport: @MainActor () -> Void

    var body: some View {
        let badgeShape = RoundedRectangle(cornerRadius: iconBadgeSize * 0.28, style: .continuous)

        VelaGroupedCard(cornerRadius: 24, padding: 0) {
            ZStack(alignment: .top) {
                VelaHeroBackdrop(accentColor: palette.brandAccent, height: 156)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .white, location: 0.0),
                                .init(color: .white.opacity(0.55), location: 0.58),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                VStack(alignment: .leading, spacing: 14) {
                    ZStack {
                        badgeShape.fill(palette.brandAccent.opacity(palette.isDark ? 0.24 : 0.14))
                        badgeShape.strokeBorder(
                            palette.brandAccent.opacity(colorSchemeContrast == .increased ? 0.70 : 0.24),
                            lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.5
                        )
                        Image(systemName: "bag.fill")
                            .font(.title2.weight(.semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(palette.brandAccent)
                    }
                    .frame(width: iconBadgeSize, height: iconBadgeSize)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(
                            "Discover & Download",
                            comment: "Headline on the welcoming first-visit Store showcase card when no sources are added yet."
                        )
                        .font(.title3.bold())
                        .foregroundStyle(palette.primaryForeground)
                        .fixedSize(horizontal: false, vertical: true)

                        Text(
                            "Search 177 App Store regions above, add an HTTPS AltStore source to follow releases, or download an IPA directly from a verified HTTPS URL.",
                            comment: "Description on the first-visit Store showcase card."
                        )
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryForeground)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { launchButtons }
                        VStack(alignment: .leading, spacing: 10) { launchButtons }
                    }
                    .padding(.top, 2)
                }
                .padding(20)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    @ViewBuilder
    private var launchButtons: some View {
        Button(action: onManageSources) {
            Label("Add HTTPS Source", systemImage: "plus.circle")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.glassProminent)

        Button(action: onOpenHTTPSImport) {
            Label("Download from HTTPS URL", systemImage: "link.badge.plus")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.glass)
    }
}

/// Compact Apple App Store–style capsule action pill (`minWidth: 72, minHeight: 32`)
/// wrapped in a 44pt accessible hit target for effortless scanning and tapping.
struct StoreCompactPillButton: View {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let title: LocalizedStringResource
    let accessibilityLabel: LocalizedStringResource?
    let tint: Color
    let palette: VelaPalette
    let action: @MainActor () -> Void

    init(
        _ title: LocalizedStringResource,
        accessibilityLabel: LocalizedStringResource? = nil,
        tint: Color,
        palette: VelaPalette,
        action: @escaping @MainActor () -> Void
    ) {
        self.title = title
        self.accessibilityLabel = accessibilityLabel
        self.tint = tint
        self.palette = palette
        self.action = action
    }

    var body: some View {
        let shape = Capsule(style: .continuous)

        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minWidth: 72, minHeight: 32)
                .background(tint.opacity(palette.isDark ? 0.22 : 0.13), in: shape)
                .overlay {
                    shape.strokeBorder(
                        colorSchemeContrast == .increased ? tint : .clear,
                        lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.0
                    )
                }
                .frame(minWidth: 72, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(accessibilityLabel ?? title))
    }
}
