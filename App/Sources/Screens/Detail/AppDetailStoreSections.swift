import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning
import VelaStore

struct AppDetailChangesCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isExpanded: Bool = false

    let installedVersion: String?
    let latestVersion: String?
    let releaseChannel: String
    let releaseNotes: String?

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme, mode: appearanceMode,
            contrast: colorSchemeContrast, reduceTransparency: reduceTransparency
        )
        let trimmedNotes = releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let canCollapse = trimmedNotes.count > 120 || trimmedNotes.contains("\n")

        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("What's New", comment: "Editorial section heading for release notes on App Detail.")
                        .font(.headline)
                        .foregroundStyle(palette.primaryForeground)
                    Spacer(minLength: 8)
                    if let displayVersion = latestVersion ?? installedVersion, !displayVersion.isEmpty {
                        LTRIsolatedText(displayVersion, font: .caption, isSelectable: false)
                            .foregroundStyle(palette.secondaryForeground)
                    }
                }

                if let installedVersion, let latestVersion, installedVersion != latestVersion {
                    LTRIsolatedText("\(installedVersion) → \(latestVersion)", font: .subheadline, isSelectable: false)
                        .foregroundStyle(palette.brandAccent)
                        .fontWeight(.medium)
                }

                if !releaseChannel.isEmpty && releaseChannel.lowercased() != "stable" {
                    AdaptiveDetailRow("Release Channel", verbatimValue: releaseChannel)
                }

                if !trimmedNotes.isEmpty {
                    Text(verbatim: trimmedNotes)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryForeground)
                        .lineLimit(isExpanded || !canCollapse ? nil : 3)
                        .fixedSize(horizontal: false, vertical: true)

                    if canCollapse {
                        Button {
                            if reduceMotion {
                                isExpanded.toggle()
                            } else {
                                withAnimation(.snappy(duration: 0.22)) { isExpanded.toggle() }
                            }
                        } label: {
                            if isExpanded {
                                Text("Show Less", comment: "Toggle button collapsing expanded release notes.")
                            } else {
                                Text("Show More", comment: "Toggle button expanding truncated release notes.")
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.brandAccent)
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct StoreRouteEvidenceCard: View {
    let route: AcquisitionRouteDecision

    var body: some View {
        switch route {
        case .directAuthorizedDownload(_, _, let domain, _):
            let isolatedDomain = "\u{2066}\(domain)\u{2069}"
            VelaStatusBanner(
                "Direct HTTPS download available",
                message: "Package integrity is verified before signing.",
                tone: .positive
            )
            .accessibilityHint("Source domain \(isolatedDomain)")

        case .handoffToAppStore(_, _, _, let explanation),
             .handoffToTestFlight(_, _, _, let explanation):
            VelaStatusBanner("Opens outside Vela", message: "\(explanation)", tone: .neutral)

        case .blocked(let error, _):
            VelaStatusBanner(verbatim: error.userSummary, message: error.correctiveAction, tone: .attention)
        }
    }
}

struct StoreVersionHistoryCard: View {
    @Environment(\.locale) private var locale

    @State private var isShowingAllVersions: Bool = false

    let versions: [SourceVersionEntry]
    let onDownloadVersion: (@MainActor (SourceVersionEntry) -> Void)?

    init(
        versions: [SourceVersionEntry],
        onDownloadVersion: (@MainActor (SourceVersionEntry) -> Void)? = nil
    ) {
        self.versions = versions
        self.onDownloadVersion = onDownloadVersion
    }

    private var displayedVersions: [SourceVersionEntry] {
        isShowingAllVersions ? versions : Array(versions.prefix(5))
    }

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Source Versions").font(.headline)
                    Spacer()
                    Text(verbatim: "\(versions.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }

                ForEach(displayedVersions, id: \.stableVersionKey) { entry in
                    if entry.stableVersionKey != displayedVersions.first?.stableVersionKey { Divider() }
                    versionRow(entry)
                }

                if versions.count > 5 {
                    Button { isShowingAllVersions.toggle() } label: {
                        if isShowingAllVersions {
                            Text("Show Fewer Versions", comment: "Toggle button collapsing an expanded version history list.")
                                .frame(maxWidth: .infinity, minHeight: 36)
                        } else {
                            Text("Show All Versions (\(versions.count))", comment: "Toggle button expanding the full version history list with total version count.")
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }

    private func versionRow(_ entry: SourceVersionEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    versionHeaderMeta(entry)
                    Spacer(minLength: 8)
                    versionDownloadButton(entry)
                }
                VStack(alignment: .leading, spacing: 8) {
                    versionHeaderMeta(entry)
                    versionDownloadButton(entry)
                }
            }

            if let notes = entry.localizedDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
               !notes.isEmpty {
                Text(verbatim: notes)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func versionHeaderMeta(_ entry: SourceVersionEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                LTRIsolatedText(entry.displayVersionWithBuild, font: .subheadline, isSelectable: false)
                    .fontWeight(.semibold)
                LTRIsolatedText(entry.channel, font: .caption, isSelectable: false)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                if let size = entry.size, size > 0 {
                    Text(size.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let minOS = entry.minOSVersion, !minOS.isEmpty {
                    LTRIsolatedText("iOS \(minOS)+", font: .caption, isSelectable: false)
                        .foregroundStyle(.secondary)
                }
                if let releaseDate = entry.parsedDate {
                    Text(releaseDate, format: .dateTime.year().month().day())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func versionDownloadButton(_ entry: SourceVersionEntry) -> some View {
        if let onDownloadVersion, entry.downloadURL != nil {
            Button("Download") {
                onDownloadVersion(entry)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
    }
}

extension AppDetailScreen {
    @ViewBuilder
    func storeScreenshotsSection(for listing: SourceAppListing) -> some View {
        ScreenshotGallerySection(urls: listing.screenshotURLs)
    }

    func storeVersionHistorySection(feed: AltSourceFeed, listing: SourceAppListing) -> some View {
        StoreVersionHistoryCard(versions: listing.versions) { entry in
            downloadStoreVersion(entry, feed: feed, listing: listing)
        }
    }

    func downloadStoreVersion(
        _ entry: SourceVersionEntry,
        feed: AltSourceFeed,
        listing: SourceAppListing
    ) {
        let route = resolveStoreRoute(listing: listing, version: entry)
        switch route {
        case .directAuthorizedDownload(let url, let digest, _, _):
            Task {
                let matchingAppID = coordinator.library.records.first {
                    $0.bundleIdentifier == listing.bundleIdentifier
                }?.id
                if let jobID = await coordinator.startLiveDownload(
                    appName: listing.name,
                    bundleID: listing.bundleIdentifier,
                    remoteURL: url,
                    expectedSHA256: digest,
                    sourceName: feed.name,
                    sourceID: listing.sourceID,
                    version: entry.version,
                    expectedTotalBytes: entry.size,
                    appID: matchingAppID
                ) {
                    coordinator.router.open(
                        .job(jobID: jobID, accountScope: coordinator.store.activePurchasingAccountID)
                    )
                } else if let error = coordinator.activity.lastError {
                    setActionFeedback(DetailActionFeedback(message: .verbatim(error.userSummary), tone: .critical))
                }
            }
        case .blocked(let error, _):
            setActionFeedback(DetailActionFeedback(message: .verbatim(error.userSummary), tone: .critical))
        case .handoffToAppStore, .handoffToTestFlight:
            break
        }
    }

    func libraryPrimaryActionID(record: AppRecord, job: JobRecord?) -> String {
        if let job, !job.stage.isTerminal {
            return job.stage == .checkingInstallation ? "checkStatus" : "cancel"
        }
        if job?.stage == .restoreIncomplete { return "retryRestore" }
        return record.copyKind.rawValue
    }

    func libraryPrimaryActionTitle(record: AppRecord, job: JobRecord?) -> LocalizedStringResource {
        if let job, !job.stage.isTerminal {
            return job.stage == .checkingInstallation ? "Check Status" : "Cancel"
        }
        if job?.stage == .restoreIncomplete { return "Retry Restore" }
        switch record.copyKind {
        case .installedOnDevice: return "Refresh"
        case .guestInVela: return "Run in Vela"
        case .savedFile, .signedOutput: return "Review Options"
        case .inactiveBackup: return "Restore"
        }
    }

    func storeActionID(for route: AcquisitionRouteDecision) -> String {
        switch route {
        case .directAuthorizedDownload: "download"
        case .handoffToAppStore: "handoffAppStore"
        case .handoffToTestFlight: "handoffTestFlight"
        case .blocked: "blocked"
        }
    }

    func storeActionTitle(for route: AcquisitionRouteDecision) -> LocalizedStringResource {
        switch route {
        case .directAuthorizedDownload: "Download"
        case .handoffToAppStore: "Open in App Store"
        case .handoffToTestFlight: "Open in TestFlight"
        case .blocked: "Explain"
        }
    }

    func copyKindTag(_ kind: AppCopyKind) -> LocalizedStringResource {
        switch kind {
        case .savedFile: "Saved file"
        case .signedOutput: "Signed Output"
        case .installedOnDevice: "On Device"
        case .inactiveBackup: "Inactive backup"
        case .guestInVela: "In Vela"
        }
    }

    func copyKindTone(_ kind: AppCopyKind, expiry: Date?) -> VelaStatusTone {
        if kind == .installedOnDevice, let expiry, expiry.timeIntervalSinceNow <= 48 * 3600 {
            return .attention
        }
        return kind == .installedOnDevice || kind == .guestInVela ? .positive : .neutral
    }

    func originSummary(_ origin: AppOriginProvenance) -> String {
        if let publisher = origin.publisherName, let domain = origin.sourceDomain {
            return "\(publisher) · \u{2066}\(domain)\u{2069}"
        }
        if let domain = origin.sourceDomain { return "\u{2066}\(domain)\u{2069}" }
        return origin.publisherName ?? "\u{2066}\(origin.kind.rawValue)\u{2069}"
    }
}

private extension SourceVersionEntry {
    var stableVersionKey: String {
        "\(version)::\(buildVersion ?? "none")::\(channel)::\(downloadURL?.absoluteString ?? dateString ?? "entry")"
    }
}
