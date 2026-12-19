import SwiftUI
import VelaCore
import VelaDesignSystem

/// Edge-to-edge iOS 27 editorial App Store hero header for Library and Store app details.
struct AppDetailHeaderCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let originLine: String
    let copyKindLabel: LocalizedStringResource
    let copyKindTone: VelaStatusTone
    let iconImage: Image?
    let remoteIconURL: URL?
    let iconAccentHex: String?
    let accentColor: Color?
    let actionID: String
    let actionTitle: LocalizedStringResource
    let secondaryActionIcon: String?
    let secondaryActionLabel: LocalizedStringResource?
    let onPrimaryAction: @MainActor () -> Void
    let onSecondaryAction: (@MainActor () -> Void)?

    init(
        title: String,
        originLine: String,
        copyKindLabel: LocalizedStringResource,
        copyKindTone: VelaStatusTone,
        iconImage: Image? = nil,
        remoteIconURL: URL? = nil,
        iconAccentHex: String?,
        accentColor: Color?,
        actionID: String,
        actionTitle: LocalizedStringResource,
        secondaryActionIcon: String? = nil,
        secondaryActionLabel: LocalizedStringResource? = nil,
        onPrimaryAction: @escaping @MainActor () -> Void,
        onSecondaryAction: (@MainActor () -> Void)? = nil
    ) {
        self.title = title
        self.originLine = originLine
        self.copyKindLabel = copyKindLabel
        self.copyKindTone = copyKindTone
        self.iconImage = iconImage
        self.remoteIconURL = remoteIconURL
        self.iconAccentHex = iconAccentHex
        self.accentColor = accentColor
        self.actionID = actionID
        self.actionTitle = actionTitle
        self.secondaryActionIcon = secondaryActionIcon
        self.secondaryActionLabel = secondaryActionLabel
        self.onPrimaryAction = onPrimaryAction
        self.onSecondaryAction = onSecondaryAction
    }

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 14) {
                    appIcon(palette: palette)
                    identityAndActions(palette: palette)
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    appIcon(palette: palette)
                    identityAndActions(palette: palette)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 18)
        .background(alignment: .top) {
            VelaHeroBackdrop(accentColor: accentColor, height: 220)
        }
    }

    @ViewBuilder
    private func appIcon(palette: VelaPalette) -> some View {
        Group {
            if let remoteIconURL, iconImage == nil {
                StoreRemoteAppIconBadge(
                    appName: title,
                    iconURL: remoteIconURL,
                    artworkColor: iconAccentHex.flatMap(VelaRGBColor.init(hex:)),
                    size: .header
                )
            } else {
                VelaAppIconBadge(
                    appName: title,
                    image: iconImage,
                    artworkColor: iconAccentHex.flatMap(VelaRGBColor.init(hex:)),
                    size: .header
                )
            }
        }
        .shadow(
            color: Color(.sRGB, white: 0.0, opacity: palette.isDark ? 0.36 : 0.14),
            radius: 12,
            x: 0,
            y: 6
        )
    }

    private func identityAndActions(palette: VelaPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(palette.primaryForeground)
                .fixedSize(horizontal: false, vertical: true)

            Text(originLine)
                .font(.subheadline)
                .foregroundStyle(palette.secondaryForeground)
                .fixedSize(horizontal: false, vertical: true)

            VelaStatusTag(copyKindLabel, tone: copyKindTone)
                .padding(.top, 2)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    GestureLockedActionButton(
                        actionID: actionID,
                        title: actionTitle,
                        prominence: .prominent,
                        tint: accentColor,
                        action: onPrimaryAction
                    )

                    if let secondaryActionIcon, let secondaryActionLabel, let onSecondaryAction {
                        Button(action: onSecondaryAction) {
                            Image(systemName: secondaryActionIcon)
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                        .accessibilityLabel(secondaryActionLabel)
                    }
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// App Store–style horizontal info ribbon for Library records.
struct AppDetailLibraryMetricRibbon: View {
    @Environment(\.locale) private var locale

    let versionText: String
    let sizeBytes: Int64?
    let copyKindLabel: LocalizedStringResource
    let minimumOS: String?
    let signingTeamID: String?
    let expiryDate: Date?
    let extensionCount: Int

    var body: some View {
        VelaMetricRibbon {
            VelaMetricColumn(eyebrow: "Version", verbatimValue: "\u{2066}\(versionText)\u{2069}")

            if let sizeBytes, sizeBytes > 0 {
                VelaMetricColumn(
                    eyebrow: "Size",
                    verbatimValue: sizeBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
                )
            } else {
                VelaMetricColumn(eyebrow: "Type", value: copyKindLabel)
            }

            if let minimumOS, !minimumOS.isEmpty {
                VelaMetricColumn(eyebrow: "Min OS", verbatimValue: "\u{2066}iOS \(minimumOS)+\u{2069}")
            } else if let signingTeamID, !signingTeamID.isEmpty {
                VelaMetricColumn(eyebrow: "Team", verbatimValue: "\u{2066}\(signingTeamID)\u{2069}")
            } else if sizeBytes != nil && (sizeBytes ?? 0) > 0 {
                VelaMetricColumn(eyebrow: "Type", value: copyKindLabel)
            }

            if let expiryDate {
                if expiryDate.timeIntervalSinceNow <= 0 {
                    VelaMetricColumn(eyebrow: "Expiry", value: "Expired", showsDivider: false)
                } else {
                    VelaMetricColumn(
                        eyebrow: "Expiry",
                        verbatimValue: expiryDate.formatted(.dateTime.month(.abbreviated).day().locale(locale)),
                        showsDivider: false
                    )
                }
            } else {
                VelaMetricColumn(
                    eyebrow: "Extensions",
                    verbatimValue: extensionCount.formatted(.number.locale(locale)),
                    showsDivider: false
                )
            }
        }
    }
}

/// App Store–style horizontal info ribbon for Store listings.
struct AppDetailStoreMetricRibbon: View {
    @Environment(\.locale) private var locale

    let versionText: String?
    let sizeBytes: Int64?
    let minimumOS: String?
    let sourceDomain: String

    var body: some View {
        VelaMetricRibbon {
            VelaMetricColumn(eyebrow: "Version", verbatimValue: versionText.map { "\u{2066}\($0)\u{2069}" } ?? "—")

            VelaMetricColumn(
                eyebrow: "Size",
                verbatimValue: formattedSize
            )

            VelaMetricColumn(
                eyebrow: "Min OS",
                verbatimValue: minimumOS.flatMap { $0.isEmpty ? nil : "\u{2066}iOS \($0)+\u{2069}" } ?? "—"
            )

            VelaMetricColumn(
                eyebrow: "Source",
                verbatimValue: "\u{2066}\(sourceDomain)\u{2069}",
                showsDivider: false
            )
        }
    }

    private var formattedSize: String {
        guard let sizeBytes, sizeBytes > 0 else { return "—" }
        return sizeBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
    }
}

/// Export & share controls rendered on Library Detail for verified `.signedOutput` records.
struct SignedIPAExportActionsBar: View {
    let signedArchiveURL: URL
    let onExport: @MainActor () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    exportButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    exportButtons
                }
            }
        }
    }

    @ViewBuilder
    private var exportButtons: some View {
        Button(action: onExport) {
            Label("Save Signed IPA", systemImage: "square.and.arrow.up")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.glassProminent)

        ShareLink(item: signedArchiveURL) {
            Label("Share IPA", systemImage: "paperplane")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.glass)
    }
}

/// Airy floating Liquid Glass action pills at the footer of App Detail (no grouped card cage).
struct AppDetailHelpCard: View {
    let onAskAboutApp: @MainActor () -> Void
    let onReviewOptions: (@MainActor () -> Void)?

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actionButtons }
                VStack(spacing: 10) { actionButtons }
            }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button(action: onAskAboutApp) {
            Label {
                Text("Ask Vela Help", comment: "Glass action pill opening contextual Vela Help for the current app.")
            } icon: {
                Image(systemName: "questionmark.bubble")
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.glass)

        if let onReviewOptions {
            Button(action: onReviewOptions) {
                Label {
                    Text("Signing Options", comment: "Glass action pill opening signing and review options for the current app.")
                } icon: {
                    Image(systemName: "slider.horizontal.3")
                }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.glass)
        }
    }
}
