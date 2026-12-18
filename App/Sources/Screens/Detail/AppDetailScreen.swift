import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning
import VelaStore

struct AppDetailScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.openURL) private var openURL

    @State private var pendingRemovalRecord: AppRecord?
    @State private var showTechnicalError = false
    @State private var actionFeedback: DetailActionFeedback?
    @State private var exportDocument: VelaSignedIPADocument?
    @State private var exportFilename: String = "SignedApp.ipa"
    @State private var isExportingSignedIPA = false

    let coordinator: VelaAppCoordinator
    let subject: AppDetailSubject

    var body: some View {
        switch subject {
        case .library(let appID):
            if let record = coordinator.library.record(id: appID) {
                libraryDetailBody(for: record)
            } else {
                VelaEmptyStateView(
                    "App not found",
                    systemImage: "questionmark.app",
                    description: "This app record is no longer in your Vela Library."
                )
            }

        case .store(let sourceID, let bundleIdentifier):
            if let pair = coordinator.store.listing(
                sourceID: sourceID,
                bundleIdentifier: bundleIdentifier
            ) {
                storeDetailBody(feed: pair.0, listing: pair.1)
            } else {
                VelaEmptyStateView(
                    "Listing unavailable",
                    systemImage: "bag",
                    description: "Refresh sources in Store to load the latest information for this app."
                )
            }
        }
    }

    private func libraryDetailBody(for record: AppRecord) -> some View {
        let activeJob = coordinator.activity.activeJob(forAppID: record.id)
            ?? coordinator.activity.jobs.first(where: {
                $0.appID == record.id && ($0.stage == .restoreIncomplete || $0.stage == .failed)
            })
        let readiness = assessLibraryRecord(record)
        let matchingListing = findStoreListing(for: record)
        let accentColor = resolvedAccent(hex: record.iconAccentHex)
        let preferInspector = horizontalSizeClass != .compact
        let localIcon = AppIconCache.shared.image(
            forRelativePath: record.iconRelativePath,
            rootDirectory: coordinator.fileStore.rootDirectory
        )
        let exportableSignedURL = resolvedSignedArchiveURL(for: record)

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AppDetailHeaderCard(
                    title: record.displayName,
                    versionText: record.version.formattedDisplayVersion,
                    bundleIdentifier: record.bundleIdentifier,
                    originLine: originSummary(record.origin),
                    copyKindLabel: copyKindTag(record.copyKind),
                    copyKindTone: copyKindTone(record.copyKind, expiry: record.effectiveExpiryDate),
                    iconImage: localIcon,
                    iconAccentHex: record.iconAccentHex,
                    accentColor: accentColor,
                    actionID: libraryPrimaryActionID(record: record, job: activeJob),
                    actionTitle: libraryPrimaryActionTitle(record: record, job: activeJob)
                ) {
                    handleLibraryPrimaryAction(record: record, job: activeJob)
                }

                if let exportableSignedURL {
                    SignedIPAExportActionsBar(signedArchiveURL: exportableSignedURL) {
                        exportDocument = VelaSignedIPADocument(fileURL: exportableSignedURL)
                        exportFilename = "\(SafePath.sanitizeDisplayFilename(record.displayName, fallback: "SignedApp")).ipa"
                        isExportingSignedIPA = true
                    }
                }

                if let actionFeedback {
                    DetailActionFeedbackBanner(feedback: actionFeedback) {
                        self.actionFeedback = nil
                    }
                }

                AppDetailDecisionSection(
                    readiness: readiness,
                    onRoute: { coordinator.router.open($0, preferInspector: preferInspector) },
                    onExplain: {
                        coordinator.openContextualHelp(
                            appID: record.id,
                            jobID: activeJob?.id,
                            preferInspector: preferInspector
                        )
                    }
                )

                if let activeJob {
                    AppDetailJobSection(
                        job: activeJob, accentColor: accentColor, showTechnicalError: $showTechnicalError,
                        onCancel: { cancelJob(activeJob) },
                        onOpenJob: { coordinator.router.open(.job(jobID: $0, accountScope: activeJob.accountID)) },
                        onRetryRestore: { retryRestoreOnly(activeJob) },
                        onExplain: {
                            coordinator.openContextualHelp(appID: record.id, jobID: activeJob.id, preferInspector: preferInspector)
                        }
                    )
                }

                if let listing = matchingListing,
                   let latest = listing.versions.first(where: { $0.platform.isIOSFamily }) ?? listing.versions.first {
                    AppDetailChangesCard(
                        installedVersion: record.version.formattedDisplayVersion,
                        latestVersion: latest.displayVersionWithBuild,
                        releaseChannel: latest.channel,
                        releaseNotes: latest.localizedDescription
                    )
                } else if let notes = record.version.releaseNotes, !notes.isEmpty {
                    AppDetailChangesCard(
                        installedVersion: record.version.formattedDisplayVersion,
                        latestVersion: nil,
                        releaseChannel: record.version.releaseChannel,
                        releaseNotes: notes
                    )
                }

                AppDetailMetadataCard(
                    bundleIdentifier: record.bundleIdentifier,
                    minimumOS: record.version.minimumOSVersion,
                    sizeBytes: record.version.sizeBytes,
                    sha256Digest: record.version.sha256Digest,
                    signingTeamID: record.signingTeamID,
                    certificateExpiry: readiness.certificateExpiry,
                    profileExpiry: readiness.profileExpiry ?? record.effectiveExpiryDate,
                    extensionBundleIDs: record.embeddedExtensionBundleIDs,
                    declaredPermissions: matchingListing?.permissions ?? [],
                    sourcePrivacyText: matchingListing?.privacyTextDeclaredBySource
                )

                if record.copyKind == .guestInVela {
                    GuestContainerSection(
                        coordinator: coordinator,
                        appID: record.id,
                        bundleIdentifier: record.bundleIdentifier,
                        sourceID: record.origin.sourceID ?? "local",
                        releaseChannel: record.version.releaseChannel
                    )
                }

                AppDetailHelpCard(
                    onAskAboutApp: {
                        coordinator.openContextualHelp(appID: record.id, jobID: activeJob?.id, preferInspector: preferInspector)
                    },
                    onReviewOptions: { coordinator.router.activeSheet = .reviewOptions(appID: record.id) }
                )
            }
            .padding()
        }
        .navigationTitle(record.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .velaNavigationBarMinimization()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More Actions", systemImage: "ellipsis.circle") {
                    Button("Review Options", systemImage: "slider.horizontal.3") {
                        coordinator.router.activeSheet = .reviewOptions(appID: record.id)
                    }
                    if record.copyKind == .installedOnDevice {
                        Button("Refresh Signing", systemImage: "arrow.clockwise") {
                            coordinator.router.open(.settings(section: SettingsSectionKind.refreshSchedule.rawValue))
                        }
                    }
                    Button("Ask about this app", systemImage: "questionmark.circle") {
                        coordinator.openContextualHelp(
                            appID: record.id,
                            jobID: activeJob?.id,
                            preferInspector: preferInspector
                        )
                    }
                    Button("Support Report", systemImage: "doc.text.magnifyingglass") {
                        coordinator.buildSupportReport(for: activeJob?.id)
                    }
                    if !record.isHostApp {
                        Divider()
                        Button(
                            record.isHidden ? "Unhide App" : "Hide App",
                            systemImage: record.isHidden ? "eye" : "eye.slash"
                        ) {
                            Task { await coordinator.toggleHiddenState(for: record.id) }
                        }
                        Button("Remove from Vela", systemImage: "trash", role: .destructive) {
                            pendingRemovalRecord = record
                        }
                    }
                }
            }
        }
        .fileExporter(
            isPresented: $isExportingSignedIPA,
            document: exportDocument,
            contentType: VelaSignedIPADocument.ipaContentType,
            defaultFilename: exportFilename
        ) { _ in
            exportDocument = nil
        }
        .confirmationDialog(
            "Remove app from Vela?",
            item: $pendingRemovalRecord,
            titleVisibility: .visible
        ) { target in
            Button("Remove \(target.displayName)", role: .destructive) {
                coordinator.library.removeRecord(id: target.id)
                coordinator.router.libraryPath.removeAll { $0 == .library(appID: target.id) }
                if coordinator.router.selectedSplitSubject == .library(appID: target.id) {
                    coordinator.router.selectedSplitSubject = nil
                }
                coordinator.refreshLibraryBanner()
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            if target.copyKind == .installedOnDevice {
                Text("This forgets Vela's managed record without uninstalling \(target.displayName). The active device slot remains occupied until removed from the device.")
            } else {
                Text("Removes \(target.displayName) from your Vela Library.")
            }
        }
    }

    private func storeDetailBody(feed: AltSourceFeed, listing: SourceAppListing) -> some View {
        let latest = listing.versions.first(where: { $0.platform.isIOSFamily }) ?? listing.versions.first
        let installedMatch = coordinator.library.records.first {
            $0.bundleIdentifier == listing.bundleIdentifier
        }
        let route = resolveStoreRoute(listing: listing, version: latest)
        let accentColor = resolvedAccent(hex: listing.tintColorHex)
        let preferInspector = horizontalSizeClass != .compact

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AppDetailHeaderCard(
                    title: listing.name,
                    versionText: latest?.displayVersionWithBuild,
                    bundleIdentifier: listing.bundleIdentifier,
                    originLine: "\(listing.developerName) · \u{2066}\(feed.domain)\u{2069}",
                    copyKindLabel: "Store Listing",
                    copyKindTone: .neutral,
                    remoteIconURL: listing.iconURL,
                    iconAccentHex: listing.tintColorHex,
                    accentColor: accentColor,
                    actionID: storeActionID(for: route),
                    actionTitle: storeActionTitle(for: route)
                ) {
                    handleStoreRouteAction(
                        route: route,
                        listing: listing,
                        version: latest,
                        openExternalURL: { openURL($0) },
                        preferInspector: preferInspector
                    )
                }

                if let actionFeedback {
                    DetailActionFeedbackBanner(feedback: actionFeedback) {
                        self.actionFeedback = nil
                    }
                }

                StoreRouteEvidenceCard(route: route)
                storeScreenshotsSection(for: listing)

                if let latest {
                    AppDetailChangesCard(
                        installedVersion: installedMatch?.version.formattedDisplayVersion,
                        latestVersion: latest.displayVersionWithBuild,
                        releaseChannel: latest.channel,
                        releaseNotes: latest.localizedDescription ?? listing.localizedDescription
                    )
                }

                AppDetailMetadataCard(
                    bundleIdentifier: listing.bundleIdentifier,
                    minimumOS: latest?.minOSVersion,
                    sizeBytes: latest?.size,
                    sha256Digest: latest?.sha256,
                    signingTeamID: nil,
                    certificateExpiry: nil,
                    profileExpiry: nil,
                    extensionBundleIDs: [],
                    declaredPermissions: listing.permissions,
                    sourcePrivacyText: listing.privacyTextDeclaredBySource
                )

                storeVersionHistorySection(feed: feed, listing: listing)

                AppDetailHelpCard(
                    onAskAboutApp: {
                        coordinator.openContextualHelp(appID: installedMatch?.id, jobID: nil, preferInspector: preferInspector)
                    },
                    onReviewOptions: nil
                )
            }
            .padding()
        }
        .navigationTitle(listing.name)
        .navigationBarTitleDisplayMode(.inline)
        .velaNavigationBarMinimization()
    }

    func setActionFeedback(_ feedback: DetailActionFeedback?) {
        actionFeedback = feedback
    }

    private func resolvedSignedArchiveURL(for record: AppRecord) -> URL? {
        guard record.copyKind == .signedOutput,
              let relativePath = record.archiveRelativePath,
              !relativePath.isEmpty,
              let safe = try? SafePath.resolve(relativePath: relativePath, inside: coordinator.fileStore.rootDirectory),
              FileManager.default.fileExists(atPath: safe.resolvedURL.path) else {
            return nil
        }
        return safe.resolvedURL
    }

    private func resolvedAccent(hex: String?) -> Color? {
        let resolved = ArtworkTintResolver().resolveAdapted(
            artworkColor: hex.flatMap(VelaRGBColor.init(hex:)),
            colorScheme: colorScheme,
            contrast: colorSchemeContrast
        )
        return resolved.usedFallback ? nil : resolved.color
    }
}
