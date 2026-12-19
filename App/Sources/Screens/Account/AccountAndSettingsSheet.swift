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
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: coordinator.appearanceMode,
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
                                    systemImage: "key.fill",
                                    badgeColor: .blue,
                                    palette: palette
                                )
                            }
                        }

                        if matches(.appleAccounts) {
                            NavigationLink(value: SettingsSectionKind.appleAccounts) {
                                settingsRow(
                                    title: "Store Accounts",
                                    subtitle: storeAccountSummary,
                                    systemImage: "person.crop.circle.fill",
                                    badgeColor: .indigo,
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
                                    systemImage: "arrow.clockwise",
                                    badgeColor: .orange,
                                    palette: palette
                                )
                            }
                        }

                        if matches(.backups) {
                            NavigationLink(value: SettingsSectionKind.backups) {
                                settingsRow(
                                    title: "Backups & Restore",
                                    subtitle: backupSummary,
                                    systemImage: "lock.doc.fill",
                                    badgeColor: .green,
                                    palette: palette
                                )
                            }
                        }

                        if matches(.storage) {
                            NavigationLink(value: SettingsSectionKind.storage) {
                                settingsRow(
                                    title: "Storage Management",
                                    subtitle: storageSummary,
                                    systemImage: "internaldrive.fill",
                                    badgeColor: .purple,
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
                        NavigationLink(value: SettingsSectionKind.appearance) {
                            HStack(spacing: 12) {
                                VelaSettingsIconBadge(systemImage: "circle.lefthalf.filled", color: .cyan)
                                Text("Appearance")
                                    .font(.body)
                                    .foregroundStyle(palette.primaryForeground)
                                Spacer(minLength: 8)
                                Text(coordinator.appearanceMode.displayName)
                                    .font(.subheadline)
                                    .foregroundStyle(palette.secondaryForeground)
                            }
                            .frame(minHeight: 44)
                        }
                    } header: {
                        Text("Appearance", comment: "Settings section header for System/Light/Dark appearance.")
                    }
                }

                if matches(.privacyAndDiagnostics) {
                    PrivacyAndDiagnosticsSection(coordinator: coordinator, palette: palette)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(palette.isOLEDBlack ? .hidden : .automatic)
            .background(palette.isOLEDBlack ? palette.groupedBackground : Color.clear)
            .velaScrollEdgeFade()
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
                if let initialSection {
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
        case .appearance:
            AppearanceSettingsDestinationView(coordinator: coordinator)
        case .privacyAndDiagnostics:
            PrivacyAndDiagnosticsDestinationView(coordinator: coordinator)
        }
    }

    private func settingsRow(
        title: LocalizedStringResource,
        subtitle: Text,
        systemImage: String,
        badgeColor: Color,
        palette: VelaPalette
    ) -> some View {
        HStack(spacing: 12) {
            VelaSettingsIconBadge(systemImage: systemImage, color: badgeColor)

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
        let identityCount = coordinator.signingIdentities.count
        let profileCount = coordinator.storedProvisioningProfiles.count
        return Text("\(identityCount) identities · \(profileCount) profiles", comment: "Subtitle showing saved signing identity and provisioning profile counts.")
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
            keywords = ["appearance", "theme", "light", "dark", "oled", "black", "system", "مظهر", "داكن", "فاتح", "أسود"]
        case .privacyAndDiagnostics:
            keywords = ["privacy", "diagnostics", "health", "support", "report", "crash", "lock", "face id", "touch id", "hidden", "cloud", "ai", "api", "openai", "claude", "gemini", "خصوصية", "تشخيص", "تقرير", "قفل", "سحابة"]
        }
        return keywords.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}
