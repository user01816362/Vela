import SwiftUI
import VelaDesignSystem

struct OnboardingAppearanceStepView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let coordinator: VelaAppCoordinator
    let palette: VelaPalette

    private var gridColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            [GridItem(.flexible())]
        } else {
            [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
        }
    }

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Text("Make Vela Yours", comment: "Onboarding Step 2 headline for choosing app appearance.")
                    .font(.title.bold())
                    .foregroundStyle(palette.primaryForeground)
                    .multilineTextAlignment(.center)
                Text("Choose how Vela looks across every screen, sheet, and inspector.", comment: "Onboarding Step 2 subtitle explaining live appearance selection.")
                    .font(.body)
                    .foregroundStyle(palette.secondaryForeground)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 10)

            LazyVGrid(columns: gridColumns, spacing: 14) {
                ForEach(VelaAppearanceMode.allCases) { mode in
                    AppearancePreviewTile(
                        mode: mode,
                        isSelected: coordinator.appearanceMode == mode,
                        palette: palette
                    ) {
                        coordinator.appearanceMode = mode
                    }
                }
            }
            .sensoryFeedback(.selection, trigger: coordinator.appearanceMode)
        }
    }
}

private struct AppearancePreviewTile: View {
    @Environment(\.colorSchemeContrast) private var contrast

    let mode: VelaAppearanceMode
    let isSelected: Bool
    let palette: VelaPalette
    let onSelect: @MainActor () -> Void

    var body: some View {
        let tileShape = ConcentricRectangle(corners: .concentric(minimum: 18))

        Button(action: onSelect) {
            VStack(spacing: 10) {
                AppearanceMiniPhonePreview(mode: mode)
                    .frame(height: 108)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(palette.borderColor(for: contrast), lineWidth: 0.5)
                    }

                HStack(spacing: 6) {
                    Image(systemName: mode.symbolName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : palette.secondaryForeground)
                        .accessibilityHidden(true)

                    Text(mode.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryForeground)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : palette.tertiaryForeground)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 2)
            }
            .padding(12)
            .background { tileShape.fill(palette.groupedSurface) }
            .clipShape(tileShape)
            .overlay {
                tileShape.stroke(isSelected ? Color.accentColor : palette.borderColor(for: contrast), lineWidth: isSelected ? 2.0 : palette.borderLineWidth(for: contrast))
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityHint(Text("Applies this appearance across Vela immediately.", comment: "VoiceOver hint for an appearance preview tile during onboarding."))
    }
}

private struct AppearanceMiniPhonePreview: View {
    let mode: VelaAppearanceMode

    var body: some View {
        if mode == .system {
            HStack(spacing: 0) {
                miniCanvas(variant: .light)
                Rectangle()
                    .fill(Color.secondary.opacity(0.35))
                    .frame(width: 0.5)
                miniCanvas(variant: .dark)
            }
        } else {
            miniCanvas(variant: mode)
        }
    }

    private func miniCanvas(variant: VelaAppearanceMode) -> some View {
        let colors = PreviewThemeColors.resolve(for: variant)

        return ZStack(alignment: .bottom) {
            colors.canvas

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Capsule(style: .continuous).fill(colors.primaryInk).frame(width: 26, height: 5)
                    Spacer(minLength: 4)
                    Circle().fill(colors.secondaryInk).frame(width: 7, height: 7)
                }
                .padding(.bottom, 2)

                miniAppRow(iconColor: .blue, colors: colors)
                miniAppRow(iconColor: .indigo, colors: colors)
                Spacer(minLength: 2)
            }
            .padding(8)

            HStack(spacing: 5) {
                Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                Capsule(style: .continuous).fill(colors.primaryInk.opacity(0.7)).frame(width: 32, height: 3)
                Spacer(minLength: 2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background { Capsule(style: .continuous).fill(colors.pillFill) }
            .overlay { Capsule(style: .continuous).stroke(colors.hairline, lineWidth: 0.5) }
            .padding(.horizontal, 9)
            .padding(.bottom, 7)
        }
    }

    private func miniAppRow(iconColor: Color, colors: PreviewThemeColors) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(iconColor.opacity(0.85))
                .frame(width: 15, height: 15)
            VStack(alignment: .leading, spacing: 3) {
                Capsule(style: .continuous).fill(colors.primaryInk.opacity(0.82)).frame(width: 34, height: 4)
                Capsule(style: .continuous).fill(colors.secondaryInk).frame(width: 20, height: 3)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(colors.surface) }
        .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(colors.hairline, lineWidth: 0.5) }
    }
}

private struct PreviewThemeColors {
    let canvas: Color
    let surface: Color
    let pillFill: Color
    let primaryInk: Color
    let secondaryInk: Color
    let hairline: Color

    static func resolve(for mode: VelaAppearanceMode) -> PreviewThemeColors {
        switch mode {
        case .light, .system:
            PreviewThemeColors(
                canvas: Color(.sRGB, red: 0.949, green: 0.949, blue: 0.969, opacity: 1),
                surface: Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 1),
                pillFill: Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.88),
                primaryInk: Color(.sRGB, red: 0.11, green: 0.11, blue: 0.12, opacity: 1),
                secondaryInk: Color(.sRGB, red: 0.45, green: 0.45, blue: 0.48, opacity: 0.45),
                hairline: Color(.sRGB, white: 0.0, opacity: 0.08)
            )
        case .dark:
            PreviewThemeColors(
                canvas: Color(.sRGB, red: 0.0, green: 0.0, blue: 0.0, opacity: 1),
                surface: Color(.sRGB, red: 0.11, green: 0.11, blue: 0.118, opacity: 1),
                pillFill: Color(.sRGB, red: 0.173, green: 0.173, blue: 0.18, opacity: 0.9),
                primaryInk: Color(.sRGB, red: 0.96, green: 0.96, blue: 0.98, opacity: 1),
                secondaryInk: Color(.sRGB, red: 0.72, green: 0.72, blue: 0.76, opacity: 0.42),
                hairline: Color(.sRGB, white: 1.0, opacity: 0.10)
            )
        case .oledBlack:
            PreviewThemeColors(
                canvas: Color(.sRGB, red: 0.0, green: 0.0, blue: 0.0, opacity: 1),
                surface: Color(.sRGB, red: 0.055, green: 0.055, blue: 0.063, opacity: 1),
                pillFill: Color(.sRGB, red: 0.085, green: 0.085, blue: 0.095, opacity: 0.95),
                primaryInk: Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 1),
                secondaryInk: Color(.sRGB, red: 0.72, green: 0.72, blue: 0.72, opacity: 0.45),
                hairline: Color(.sRGB, white: 1.0, opacity: 0.16)
            )
        }
    }
}

struct OnboardingQuickStartStepView: View {
    @Environment(\.colorSchemeContrast) private var contrast

    let palette: VelaPalette
    let onImportIPA: @MainActor () -> Void
    let onAddSource: @MainActor () -> Void
    let onRestoreBackup: @MainActor () -> Void

    var body: some View {
        let groupShape = ConcentricRectangle(corners: .concentric(minimum: 20))

        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Text("You're Ready", comment: "Onboarding Step 3 headline indicating setup is complete.")
                    .font(.title.bold())
                    .foregroundStyle(palette.primaryForeground)
                    .multilineTextAlignment(.center)
                Text("Start right away or jump straight into your Library.", comment: "Onboarding Step 3 subtitle introducing optional quick-start actions.")
                    .font(.body)
                    .foregroundStyle(palette.secondaryForeground)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 10)

            VStack(spacing: 0) {
                OnboardingQuickActionRow(
                    symbolName: "doc.badge.plus",
                    tint: .blue,
                    title: LocalizedStringResource("Import an IPA from Files", comment: "Onboarding Step 3 quick-action row title to import a local IPA."),
                    detail: LocalizedStringResource("Stage an IPA package from Files to review, customize, and sign.", comment: "Onboarding Step 3 quick-action row description for importing an IPA."),
                    palette: palette,
                    action: onImportIPA
                )

                rowHairline

                OnboardingQuickActionRow(
                    symbolName: "plus.circle.fill",
                    tint: .indigo,
                    title: LocalizedStringResource("Add a Store Source", comment: "Onboarding Step 3 quick-action row title to add an HTTPS AltStore source."),
                    detail: LocalizedStringResource("Subscribe to an HTTPS AltStore feed to discover and verify releases.", comment: "Onboarding Step 3 quick-action row description for adding a Store source."),
                    palette: palette,
                    action: onAddSource
                )

                rowHairline

                OnboardingQuickActionRow(
                    symbolName: "lock.doc.fill",
                    tint: .teal,
                    title: LocalizedStringResource("Restore Encrypted Backup", comment: "Onboarding Step 3 quick-action row title to restore an encrypted Vela backup."),
                    detail: LocalizedStringResource("Bring back your apps and isolated data containers from a saved backup.", comment: "Onboarding Step 3 quick-action row description for restoring a backup."),
                    palette: palette,
                    action: onRestoreBackup
                )
            }
            .background { groupShape.fill(palette.groupedSurface) }
            .clipShape(groupShape)
            .overlay {
                groupShape.stroke(palette.borderColor(for: contrast), lineWidth: palette.borderLineWidth(for: contrast))
            }

            HStack(spacing: 8) {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryForeground)
                    .accessibilityHidden(true)
                Text("Everything stays on-device. Replay this guide anytime in Settings.", comment: "Reassuring footer caption at the bottom of Onboarding Step 3.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
        }
    }

    private var rowHairline: some View {
        Rectangle().fill(palette.hairlineSeparator).frame(height: 0.5).padding(.leading, 68)
    }
}

private struct OnboardingQuickActionRow: View {
    let symbolName: String
    let tint: Color
    let title: LocalizedStringResource
    let detail: LocalizedStringResource
    let palette: VelaPalette
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbolName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 40, height: 40)
                    .background {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(tint.opacity(palette.isOLEDBlack ? 0.22 : 0.14))
                    }
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(palette.primaryForeground)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)

                Spacer(minLength: 8)

                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.tertiaryForeground)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(minHeight: 68)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
