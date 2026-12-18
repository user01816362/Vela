import SwiftUI
import VelaDesignSystem
import VelaStore

/// Searchable 177-region App Store storefront picker keeping browsing region
/// strictly decoupled from the active Apple Account country and developer team.
struct StoreRegionPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var searchQuery: String = ""

    let catalog: StorefrontCatalog
    let selectedRegionCode: String
    let activeAccountCountryCode: String?
    let onSelectRegion: @MainActor (StorefrontRegion) -> Void

    private var matchingRegions: [StorefrontRegion] {
        catalog.search(searchQuery)
    }

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        NavigationStack {
            List {
                Section {
                    VelaStatusBanner(
                        "Browsing region only",
                        message: accountBoundaryMessage,
                        systemImage: "globe",
                        tone: .neutral
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                }

                Section {
                    ForEach(matchingRegions) { region in
                        Button {
                            onSelectRegion(region)
                            dismiss()
                        } label: {
                            regionRow(region, palette: palette)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            Text(
                                "\(region.englishName), \(region.code)",
                                comment: "VoiceOver label for a storefront region row with English name and ISO country code."
                            )
                        )
                    }
                } header: {
                    Text(
                        "Storefront Regions",
                        comment: "Section header listing available Apple App Store storefront regions."
                    )
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Storefront Region")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchQuery,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text(
                    "Search country, code, or currency",
                    comment: "Search field placeholder inside the Storefront Region picker."
                )
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
            }
        }
    }

    private var accountBoundaryMessage: LocalizedStringResource {
        if let country = activeAccountCountryCode, !country.isEmpty {
            return "Changing your browsing region never alters your Apple Account country (\(country)) or developer signing team."
        }
        return "Changing your browsing region never alters your Apple Account country or developer signing team."
    }

    private func regionRow(_ region: StorefrontRegion, palette: VelaPalette) -> some View {
        let isSelected = region.code == selectedRegionCode.uppercased()
        return HStack(spacing: 12) {
            Text(verbatim: region.flagEmoji)
                .font(.title3)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: region.localizedName)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(palette.primaryForeground)
                    .fixedSize(horizontal: false, vertical: true)

                if region.localizedName != region.englishName {
                    Text(verbatim: region.englishName)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                LTRIsolatedText(region.code, font: .footnote, isSelectable: false)
                    .foregroundStyle(palette.secondaryForeground)
                LTRIsolatedText(region.currencyCode, font: .caption2, isSelectable: false)
                    .foregroundStyle(palette.tertiaryForeground)
            }

            if isSelected {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryForeground)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
