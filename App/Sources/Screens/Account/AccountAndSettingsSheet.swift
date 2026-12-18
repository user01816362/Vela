import SwiftUI
import VelaCore
import VelaDesignSystem

/// Searchable Account & Settings sheet opened from the Account avatar (never a third tab).
/// Links to Signing Identities, Store Accounts, Refresh Schedule, Backups, Storage,
/// Appearance, and Privacy & Diagnostics (`SystemHealthSnapshot` + `SupportReportSheet`).
public struct AccountAndSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale

    @State private var searchQuery: String = ""
    @State private var navigationPath: [SettingsSectionKind] = []
    @State private var didApplyInitialSection: Bool = false

    public let coordinator: VelaAppCoordinator
    public let initialSection: SettingsSectionKind?

    public init(coordinator: VelaAppCoordinator, initialSection: SettingsSectionKind?) {
        self.coordinator = coordinator
        self.initialSection = initialSection
    }

    public var body: some View {
        @Bindable var coordinatorBindable = coordinator
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        NavigationStack(path: $navigationPath) {
            List {
                if matches(.signingIdentities) || matches(.appleAccounts) {
                    Section {
                        if matches(.signingIdentities) {
                            NavigationLink(value: SettingsSectionKind.signingIdentities) {
                                settingsRow(
                                    title: "Signing Identities",
                                    subtitle: identitiesSummary,
                                    systemImage: "key.viewfinder",
                                    palette: palette
                                )
                            }
                        }

                        if matches(.appleAccounts) {
                            NavigationLink(value: SettingsSectionKind.appleAccounts) {
                                settingsRow(
                                    title: "Store Accounts",
                                    subtitle: storeAccountSummary,
                                    systemImage: "person.2.badge.key",
                                    palette: palette
                                )
                            }
                        }
                    } header: {
                        Text("Identity & Accounts", comment: "Settings section header for signing identities and Store accounts.")
                    }
                }

                if matches(.refreshSchedule) || matches(.backups) || matches(.storage) {
                    Section {
                        if matches(.refreshSchedule) {
                            NavigationLink(value: SettingsSectionKind.refreshSchedule) {
                                settingsRow(
                                    title: "Refresh Schedule",
                                    subtitle: refreshSummary,
                                    systemImage: "arrow.clockwise.circle",
                                    palette: palette
                                )
                            }
                        }

                        if matches(.backups) {
                            NavigationLink(value: SettingsSectionKind.backups) {
                                settingsRow(
                                    title: "Backups & Restore",
                                    subtitle: backupSummary,
                                    systemImage: "lock.doc",
                                    palette: palette
                                )
                            }
                        }

                        if matches(.storage) {
                            NavigationLink(value: SettingsSectionKind.storage) {
                                settingsRow(
                                    title: "Storage Management",
                                    subtitle: storageSummary,
                                    systemImage: "internaldrive",
                                    palette: palette
                                )
                            }
                        }
                    } header: {
                        Text("Apps & Maintenance", comment: "Settings section header for refresh, backups, and storage.")
                    }
                }

                if matches(.appearance) {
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

                if matches(.privacyAndDiagnostics) {
                    privacyAndDiagnosticsSection(palette: palette)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Account & Settings")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchQuery,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("Search settings", comment: "Search prompt inside Account & Settings.")
            )
            .navigationDestination(for: SettingsSectionKind.self) { section in
                destinationView(for: section)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                guard !didApplyInitialSection else { return }
                didApplyInitialSection = true
                if let initialSection,
                   initialSection != .appearance && initialSection != .privacyAndDiagnostics {
                    navigationPath = [initialSection]
                }
            }
        }
    }

    @ViewBuilder
    private func destinationView(for section: SettingsSectionKind) -> some View {
        switch section {
        case .signingIdentities:
            SigningIdentitiesView(coordinator: coordinator)
        case .appleAccounts:
            StoreAccountPickerSheet(coordinator: coordinator, embedsNavigationStack: false)
        case .refreshSchedule:
            RefreshScheduleView(coordinator: coordinator)
        case .backups:
            BackupRestoreView(coordinator: coordinator)
        case .storage:
            StorageManagementView(coordinator: coordinator)
        case .appearance, .privacyAndDiagnostics:
            SigningIdentitiesView(coordinator: coordinator)
        }
    }

    private func privacyAndDiagnosticsSection(palette: VelaPalette) -> some View {
        Section {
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

    private func settingsRow(
        title: LocalizedStringResource,
        subtitle: Text,
        systemImage: String,
        palette: VelaPalette
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(palette.secondaryForeground)
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(palette.primaryForeground)
                subtitle
                    .font(.caption)
                    .foregroundStyle(palette.secondaryForeground)
            }
        }
        .frame(minHeight: 44)
    }

    private var identitiesSummary: Text {
        let count = coordinator.signingIdentities.count
        return Text("\(count) saved", comment: "Subtitle showing count of saved signing identities.")
    }

    private var storeAccountSummary: Text {
        if let email = coordinator.store.activePurchasingAccount?.maskedEmail {
            return Text(verbatim: "\u{2066}\(email)\u{2069}")
        }
        return Text("Not signed in", comment: "Subtitle when no Store Apple Account is signed in.")
    }

    private var refreshSummary: Text {
        if let line = coordinator.lastRefreshBatchResult?.summaryLine {
            return Text(verbatim: line)
        }
        return Text("Expiry-ordered renewal", comment: "Subtitle for Refresh Schedule setting.")
    }

    private var backupSummary: Text {
        let count = coordinator.backupSnapshots.count
        return Text("\(count) snapshots", comment: "Subtitle showing local encrypted backup snapshot count.")
    }

    private var storageSummary: Text {
        if let bytes = coordinator.systemHealthSnapshot?.availableDiskBytes {
            return Text(bytes.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
        }
        return Text("Caches & unlinked data", comment: "Subtitle for Storage Management setting.")
    }

    private func thermalLabel(_ state: ThermalStatus) -> LocalizedStringResource {
        switch state {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        }
    }

    private func matches(_ section: SettingsSectionKind) -> Bool {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        let keywords: [String]
        switch section {
        case .signingIdentities:
            keywords = ["signing", "identities", "p12", "certificate", "profile", "entitlements", "keychain", "get-task-allow", "توقيع", "شهادة", "ملف"]
        case .appleAccounts:
            keywords = ["store", "apple", "account", "2fa", "sign out", "حساب", "متجر"]
        case .refreshSchedule:
            keywords = ["refresh", "expiry", "expire", "renew", "reminder", "تجديد", "انتهاء"]
        case .backups:
            keywords = ["backup", "restore", "encrypted", "snapshot", "نسخ", "استعادة"]
        case .storage:
            keywords = ["storage", "cache", "cleanup", "unlinked", "delete", "تخزين", "ذاكرة"]
        case .appearance:
            keywords = ["appearance", "theme", "light", "dark", "system", "مظهر", "داكن", "فاتح"]
        case .privacyAndDiagnostics:
            keywords = ["privacy", "diagnostics", "health", "support", "report", "crash", "خصوصية", "تشخيص", "تقرير"]
        }
        return keywords.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}
