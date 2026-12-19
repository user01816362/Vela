import SwiftUI
import VelaCore
import VelaDesignSystem

/// Privacy, biometric App Lock, hidden-app visibility, Cloud AI key access,
/// and live `SystemHealthSnapshot` diagnostics section for Account & Settings.
struct PrivacyAndDiagnosticsSection: View {
    @Environment(\.locale) private var locale

    @State private var hiddenUnlockFeedback: String?

    let coordinator: VelaAppCoordinator
    let palette: VelaPalette

    var body: some View {
        @Bindable var lockController = coordinator.biometricLock
        let canLock = lockController.canEnableAppLock()

        Section {
            Toggle(isOn: $lockController.isAppLockEnabled) {
                HStack(spacing: 12) {
                    VelaSettingsIconBadge(systemImage: "lock.fill", color: .green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("App Lock (\(lockController.biometryDescription))")
                            .font(.body)
                            .foregroundStyle(palette.primaryForeground)
                        Text(
                            canLock
                                ? "Locks Vela when sent to the background and requires authentication to reopen."
                                : "Set up Face ID, Touch ID, or a device passcode in iOS Settings to enable App Lock."
                        )
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                    }
                }
            }
            .disabled(!canLock)
            .frame(minHeight: 44)

            if coordinator.library.records.contains(where: \.isHidden) {
                actionRow(
                    title: coordinator.library.isHiddenUnlocked ? "Hide Private Apps" : "Show Hidden Apps",
                    systemImage: coordinator.library.isHiddenUnlocked ? "eye.slash.fill" : "eye.fill",
                    badgeColor: .indigo,
                    showsChevron: false,
                    action: toggleHiddenAppsVisibility
                )
            }

            if let hiddenUnlockFeedback {
                Text(verbatim: hiddenUnlockFeedback)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryForeground)
            }

            actionRow(
                title: "Cloud Providers & API Keys…",
                systemImage: "cloud.fill",
                badgeColor: .blue,
                showsChevron: true
            ) {
                coordinator.router.presentSheet(.cloudProviders, preservingCurrent: true)
            }

            if let health = coordinator.systemHealthSnapshot {
                if let diskBytes = health.availableDiskBytes {
                    AdaptiveDetailRow("Available Storage", verbatimValue: diskBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
                }
                AdaptiveDetailRow("Thermal State") {
                    VelaStatusTag(thermalLabel(health.thermalStatus), tone: health.thermalStatus == .nominal || health.thermalStatus == .fair ? .positive : .attention)
                }
                AdaptiveDetailRow("Low Power Mode") {
                    Text(health.isLowPowerModeEnabled ? "On" : "Off")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryForeground)
                }
                if let memory = health.availableMemoryBytes {
                    AdaptiveDetailRow("Available Memory", verbatimValue: Int64(clamping: memory).formatted(ByteCountFormatStyle(style: .memory, locale: locale)))
                }
                if health.isCrashLoopDetected {
                    VelaStatusBanner(
                        "Repeated Unexpected Exits Detected",
                        message: "Vela recorded \(health.recentAbortCount) recent unexpected terminations. Guest auto-relaunch stays paused.",
                        systemImage: "exclamationmark.octagon",
                        tone: .critical
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            } else {
                Text("System health snapshot unavailable.", comment: "Placeholder before system health snapshot loads.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
            }

            actionRow(title: "Preview Support Report", systemImage: "doc.text.magnifyingglass", badgeColor: .teal, showsChevron: true) {
                coordinator.buildSupportReport(for: nil)
            }
            actionRow(title: "Show Welcome Guide", systemImage: "sparkles", badgeColor: .blue, showsChevron: false) {
                coordinator.router.activeSheet = nil
                coordinator.router.replayOnboarding()
            }
        } header: {
            Text("Privacy & Diagnostics", comment: "Settings section header for system health and redacted support reports.")
        } footer: {
            Text(
                "Support reports preview all redacted fields before you copy or share them. Signing keys, passwords, and pairing records are never exported.",
                comment: "Privacy footer under Diagnostics in Account & Settings."
            )
        }
    }

    private func actionRow(
        title: LocalizedStringResource,
        systemImage: String,
        badgeColor: Color,
        showsChevron: Bool,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VelaSettingsIconBadge(systemImage: systemImage, color: badgeColor)
                Text(title).font(.body).foregroundStyle(palette.primaryForeground)
                Spacer(minLength: 8)
                if showsChevron {
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.tertiaryForeground)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(minHeight: 44)
    }

    private func toggleHiddenAppsVisibility() {
        hiddenUnlockFeedback = nil
        if coordinator.library.isHiddenUnlocked {
            coordinator.library.isHiddenUnlocked = false
            Task { await coordinator.hiddenPrivacy.lock() }
            return
        }
        guard coordinator.biometricLock.canEnableAppLock() else {
            coordinator.library.isHiddenUnlocked = true
            return
        }
        Task {
            if await coordinator.biometricLock.unlock() {
                coordinator.library.isHiddenUnlocked = true
            } else {
                hiddenUnlockFeedback = coordinator.biometricLock.lastErrorMessage
            }
        }
    }

    private func thermalLabel(_ state: ThermalStatus) -> LocalizedStringResource {
        switch state {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        }
    }
}

/// Standalone pushed destination when a diagnostic link opens `.privacyAndDiagnostics` directly.
struct PrivacyAndDiagnosticsDestinationView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let coordinator: VelaAppCoordinator

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme, mode: coordinator.appearanceMode,
            contrast: colorSchemeContrast, reduceTransparency: reduceTransparency
        )
        List {
            PrivacyAndDiagnosticsSection(coordinator: coordinator, palette: palette)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(palette.isOLEDBlack ? .hidden : .automatic)
        .background(palette.isOLEDBlack ? palette.groupedBackground : Color.clear)
        .velaScrollEdgeFade()
        .navigationTitle("Privacy & Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Visual 2x2 theme swatch picker destination for `.appearance`.
struct AppearanceSettingsDestinationView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let coordinator: VelaAppCoordinator

    private var gridColumns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
    }

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme, mode: coordinator.appearanceMode,
            contrast: contrast, reduceTransparency: reduceTransparency
        )
        List {
            Section {
                LazyVGrid(columns: gridColumns, spacing: 14) {
                    ForEach(VelaAppearanceMode.allCases) { mode in
                        SettingsAppearanceSwatchTile(
                            mode: mode,
                            isSelected: coordinator.appearanceMode == mode,
                            palette: palette
                        ) { coordinator.appearanceMode = mode }
                    }
                }
                .sensoryFeedback(.selection, trigger: coordinator.appearanceMode)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
            } header: {
                Text("Theme", comment: "Section header above visual appearance theme swatches in Settings.")
            } footer: {
                Text("Choose how Vela looks across every screen, sheet, and inspector.", comment: "Footer describing live appearance switching in Settings.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(palette.isOLEDBlack ? .hidden : .automatic)
        .background(palette.isOLEDBlack ? palette.groupedBackground : Color.clear)
        .velaScrollEdgeFade()
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SettingsAppearanceSwatchTile: View {
    @Environment(\.colorSchemeContrast) private var contrast

    let mode: VelaAppearanceMode
    let isSelected: Bool
    let palette: VelaPalette
    let onSelect: @MainActor () -> Void

    var body: some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: 18))

        Button(action: onSelect) {
            VStack(spacing: 10) {
                SettingsThemeMiniCanvas(mode: mode)
                    .frame(height: 102)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.borderColor(for: contrast), lineWidth: 0.5) }
                HStack(spacing: 6) {
                    Image(systemName: mode.symbolName).font(.footnote.weight(.semibold))
                        .foregroundStyle(isSelected ? palette.brandAccent : palette.secondaryForeground).accessibilityHidden(true)
                    Text(mode.displayName).font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryForeground).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.body.weight(.semibold))
                        .foregroundStyle(isSelected ? palette.brandAccent : palette.tertiaryForeground).accessibilityHidden(true)
                }
                .padding(.horizontal, 2)
            }
            .padding(12)
            .background { shape.fill(palette.groupedSurface) }
            .clipShape(shape)
            .overlay {
                shape.stroke(
                    isSelected ? palette.brandAccent : palette.borderColor(for: contrast),
                    lineWidth: isSelected ? 2.0 : palette.borderLineWidth(for: contrast)
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

private struct SettingsThemeMiniCanvas: View {
    let mode: VelaAppearanceMode

    var body: some View {
        if mode == .system {
            HStack(spacing: 0) {
                swatchPane(for: .light)
                Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 0.5)
                swatchPane(for: .dark)
            }
        } else {
            swatchPane(for: mode)
        }
    }

    private func swatchPane(for variant: VelaAppearanceMode) -> some View {
        let scheme: ColorScheme = (variant == .light) ? .light : .dark
        let preview = VelaPalette.resolved(for: scheme, mode: variant)

        return ZStack(alignment: .bottom) {
            preview.groupedBackground
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Capsule(style: .continuous).fill(preview.primaryForeground).frame(width: 24, height: 5)
                    Spacer(minLength: 4)
                    Circle().fill(preview.secondaryForeground.opacity(0.45)).frame(width: 7, height: 7)
                }
                .padding(.bottom, 2)
                miniRow(tint: .blue, preview: preview)
                miniRow(tint: .indigo, preview: preview)
                Spacer(minLength: 2)
            }
            .padding(8)
            HStack(spacing: 5) {
                Circle().fill(preview.brandAccent).frame(width: 6, height: 6)
                Capsule(style: .continuous).fill(preview.primaryForeground.opacity(0.7)).frame(width: 28, height: 3)
                Spacer(minLength: 2)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background { Capsule(style: .continuous).fill(preview.elevatedSurface) }
            .overlay { Capsule(style: .continuous).stroke(preview.hairlineSeparator, lineWidth: 0.5) }
            .padding(.horizontal, 9).padding(.bottom, 7)
        }
        .environment(\.colorScheme, scheme)
    }

    private func miniRow(tint: Color, preview: VelaPalette) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(tint.opacity(0.85)).frame(width: 14, height: 14)
            VStack(alignment: .leading, spacing: 3) {
                Capsule(style: .continuous).fill(preview.primaryForeground.opacity(0.82)).frame(width: 30, height: 4)
                Capsule(style: .continuous).fill(preview.secondaryForeground.opacity(0.45)).frame(width: 18, height: 3)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(preview.groupedSurface) }
        .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(preview.hairlineSeparator, lineWidth: 0.5) }
    }
}
