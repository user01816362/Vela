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
            .disabled(!canLock)
            .frame(minHeight: 44)

            if coordinator.library.records.contains(where: \.isHidden) {
                Button {
                    toggleHiddenAppsVisibility()
                } label: {
                    Label(
                        coordinator.library.isHiddenUnlocked ? "Hide Private Apps" : "Show Hidden Apps",
                        systemImage: coordinator.library.isHiddenUnlocked ? "eye.slash" : "eye"
                    )
                }
                .frame(minHeight: 44)
            }

            if let hiddenUnlockFeedback {
                Text(verbatim: hiddenUnlockFeedback)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryForeground)
            }

            Button {
                coordinator.router.presentSheet(.cloudProviders, preservingCurrent: true)
            } label: {
                Label("Cloud Providers & API Keys…", systemImage: "cloud")
            }
            .frame(minHeight: 44)

            if let health = coordinator.systemHealthSnapshot {
                if let diskBytes = health.availableDiskBytes {
                    AdaptiveDetailRow(
                        "Available Storage",
                        verbatimValue: diskBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
                    )
                }

                AdaptiveDetailRow("Thermal State") {
                    VelaStatusTag(
                        thermalLabel(health.thermalStatus),
                        tone: health.thermalStatus == .nominal || health.thermalStatus == .fair ? .positive : .attention
                    )
                }

                AdaptiveDetailRow("Low Power Mode") {
                    Text(health.isLowPowerModeEnabled ? "On" : "Off")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryForeground)
                }

                if let memory = health.availableMemoryBytes {
                    AdaptiveDetailRow(
                        "Available Memory",
                        verbatimValue: Int64(clamping: memory).formatted(ByteCountFormatStyle(style: .memory, locale: locale))
                    )
                }

                if health.isCrashLoopDetected {
                    VelaStatusBanner(
                        "Repeated Unexpected Exits Detected",
                        message: "Vela recorded \(health.recentAbortCount) recent unexpected terminations. Guest auto-relaunch stays paused.",
                        systemImage: "exclamationmark.octagon",
                        tone: .critical
                    )
                }
            } else {
                Text("System health snapshot unavailable.", comment: "Placeholder before system health snapshot loads.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
            }

            Button {
                coordinator.buildSupportReport(for: nil)
            } label: {
                Label("Preview Support Report", systemImage: "doc.text.magnifyingglass")
            }
            .frame(minHeight: 44)
        } header: {
            Text("Privacy & Diagnostics", comment: "Settings section header for system health and redacted support reports.")
        } footer: {
            Text(
                "Support reports preview all redacted fields before you copy or share them. Signing keys, passwords, and pairing records are never exported.",
                comment: "Privacy footer under Diagnostics in Account & Settings."
            )
        }
    }

    private func toggleHiddenAppsVisibility() {
        hiddenUnlockFeedback = nil
        if coordinator.library.isHiddenUnlocked {
            coordinator.library.isHiddenUnlocked = false
            Task { await coordinator.hiddenPrivacy.lock() }
            return
        }
        if coordinator.biometricLock.canEnableAppLock() {
            Task {
                let verified = await coordinator.biometricLock.unlock()
                if verified {
                    coordinator.library.isHiddenUnlocked = true
                } else {
                    hiddenUnlockFeedback = coordinator.biometricLock.lastErrorMessage
                }
            }
        } else {
            coordinator.library.isHiddenUnlocked = true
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
            for: colorScheme,
            mode: coordinator.appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        List {
            PrivacyAndDiagnosticsSection(coordinator: coordinator, palette: palette)
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Privacy & Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Standalone pushed destination when a route opens `.appearance` directly.
struct AppearanceSettingsDestinationView: View {
    let coordinator: VelaAppCoordinator

    var body: some View {
        @Bindable var coordinatorBindable = coordinator
        List {
            Section {
                Picker(selection: $coordinatorBindable.appearanceMode) {
                    ForEach(VelaAppearanceMode.allCases) { mode in
                        Label {
                            Text(mode.displayName)
                        } icon: {
                            Image(systemName: mode.symbolName)
                        }
                        .tag(mode)
                    }
                } label: {
                    Label("Appearance", systemImage: "circle.lefthalf.filled")
                }
                .pickerStyle(.inline)
            } header: {
                Text("Appearance", comment: "Settings section header for System/Light/Dark appearance.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }
}
