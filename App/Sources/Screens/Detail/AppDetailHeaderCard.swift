import SwiftUI
import VelaCore
import VelaDesignSystem

/// Shared header card for both Library and Store app details, supporting local cached icons,
/// validated remote HTTPS artwork, WCAG-safe accent borders, and gesture-locked primary actions.
struct AppDetailHeaderCard: View {
    let title: String
    let versionText: String?
    let bundleIdentifier: String
    let originLine: String
    let copyKindLabel: LocalizedStringResource
    let copyKindTone: VelaStatusTone
    let iconImage: Image?
    let remoteIconURL: URL?
    let iconAccentHex: String?
    let accentColor: Color?
    let actionID: String
    let actionTitle: LocalizedStringResource
    let onPrimaryAction: @MainActor () -> Void

    init(
        title: String,
        versionText: String?,
        bundleIdentifier: String,
        originLine: String,
        copyKindLabel: LocalizedStringResource,
        copyKindTone: VelaStatusTone,
        iconImage: Image? = nil,
        remoteIconURL: URL? = nil,
        iconAccentHex: String?,
        accentColor: Color?,
        actionID: String,
        actionTitle: LocalizedStringResource,
        onPrimaryAction: @escaping @MainActor () -> Void
    ) {
        self.title = title
        self.versionText = versionText
        self.bundleIdentifier = bundleIdentifier
        self.originLine = originLine
        self.copyKindLabel = copyKindLabel
        self.copyKindTone = copyKindTone
        self.iconImage = iconImage
        self.remoteIconURL = remoteIconURL
        self.iconAccentHex = iconAccentHex
        self.accentColor = accentColor
        self.actionID = actionID
        self.actionTitle = actionTitle
        self.onPrimaryAction = onPrimaryAction
    }

    var body: some View {
        VelaGroupedCard(borderTint: accentColor?.opacity(0.28)) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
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

                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.title3.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if let versionText, !versionText.isEmpty {
                            LTRIsolatedText(versionText, font: .subheadline, isSelectable: false)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Unknown version")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Text(originLine)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                LTRIsolatedText(bundleIdentifier, font: .caption)
                    .foregroundStyle(.secondary)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        VelaStatusTag(copyKindLabel, tone: copyKindTone)
                        Spacer(minLength: 8)
                        GestureLockedActionButton(
                            actionID: actionID,
                            title: actionTitle,
                            prominence: .prominent,
                            tint: accentColor,
                            action: onPrimaryAction
                        )
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        VelaStatusTag(copyKindLabel, tone: copyKindTone)
                        GestureLockedActionButton(
                            actionID: actionID,
                            title: actionTitle,
                            prominence: .prominent,
                            tint: accentColor,
                            action: onPrimaryAction
                        )
                    }
                }
            }
        }
    }
}

/// Export & share controls rendered on Library Detail for verified `.signedOutput` records.
struct SignedIPAExportActionsBar: View {
    let signedArchiveURL: URL
    let onExport: @MainActor () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                exportButtons
            }
            VStack(alignment: .leading, spacing: 8) {
                exportButtons
            }
        }
    }

    @ViewBuilder
    private var exportButtons: some View {
        Button("Save Signed IPA", systemImage: "square.and.arrow.up", action: onExport)
            .buttonStyle(.borderedProminent)
            .frame(minHeight: 44)
        ShareLink(item: signedArchiveURL) {
            Label("Share IPA", systemImage: "paperplane")
                .frame(minHeight: 30)
        }
        .buttonStyle(.bordered)
    }
}
