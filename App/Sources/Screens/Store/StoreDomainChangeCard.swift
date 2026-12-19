import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaStore

/// Renders a remote HTTPS app icon inside `VelaAppIconBadge` via `AsyncImage`,
/// falling back cleanly to a contrast-checked monogram while loading or offline.
struct StoreRemoteAppIconBadge: View {
    let appName: String
    let iconURL: URL?
    let artworkColor: VelaRGBColor?
    let size: VelaAppIconSize

    init(appName: String, iconURL: URL?, artworkColor: VelaRGBColor? = nil, size: VelaAppIconSize = .row) {
        self.appName = appName
        self.iconURL = iconURL.flatMap { try? EndpointValidator.validateExternalHTTPS($0).url }
        self.artworkColor = artworkColor
        self.size = size
    }

    var body: some View {
        if let iconURL {
            AsyncImage(url: iconURL) { phase in
                if case .success(let image) = phase {
                    VelaAppIconBadge(appName: appName, image: image, artworkColor: artworkColor, size: size)
                } else {
                    VelaAppIconBadge(appName: appName, image: nil, artworkColor: artworkColor, size: size)
                }
            }
        } else {
            VelaAppIconBadge(appName: appName, image: nil, artworkColor: artworkColor, size: size)
        }
    }
}

/// Two-column domain-change comparison card reviewing `oldDomain` vs `newDomain`,
/// publisher identity, digest status, and permission deltas before trusting an update.
struct StoreDomainChangeCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let comparison: DomainChangeComparison
    let palette: VelaPalette
    let onKeepPrevious: @MainActor () -> Void
    let onTrustNewOrigin: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard(borderTint: palette.attentionForeground) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VelaStatusTag("Origin Changed", systemImage: "arrow.left.arrow.right.circle", tone: .attention)
                    Spacer()
                    VelaStatusTag(
                        verbatim: comparison.digestStatus.statusLabel,
                        tone: comparison.digestStatus.allowsInstallation ? .neutral : .critical
                    )
                }
                LTRIsolatedText(comparison.bundleIdentifier, font: .caption).foregroundStyle(palette.secondaryForeground)
                Text(verbatim: comparison.reason).font(.footnote).foregroundStyle(palette.primaryForeground)
                    .fixedSize(horizontal: false, vertical: true)

                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        stackedOrigins
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 12) { previousColumn; Divider(); newColumn }
                            stackedOrigins
                        }
                    }
                }

                if !comparison.permissionDeltas.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Permission Changes", comment: "Heading above added or changed permissions during source domain review.")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryForeground)
                        ForEach(comparison.permissionDeltas, id: \.permissionName) { delta in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(verbatim: "•").font(.caption).foregroundStyle(palette.secondaryForeground).accessibilityHidden(true)
                                LTRIsolatedText(delta.permissionName, font: .caption, isSelectable: false).foregroundStyle(palette.primaryForeground)
                                LTRIsolatedText("(\(delta.changeKind.rawValue))", font: .caption2, isSelectable: false).foregroundStyle(palette.secondaryForeground)
                            }
                        }
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { decisionButtons }
                    VStack(alignment: .leading, spacing: 8) { decisionButtons }
                }
            }
        }
    }

    private var stackedOrigins: some View {
        VStack(alignment: .leading, spacing: 10) { previousColumn; Divider(); newColumn }
    }

    private var previousColumn: some View {
        originColumn(title: "Previous Source", domain: comparison.oldDomain, publisher: comparison.oldPublisherName)
    }

    private var newColumn: some View {
        originColumn(title: "New Source", domain: comparison.newDomain, publisher: comparison.newPublisherName)
    }

    private func originColumn(title: LocalizedStringResource, domain: String, publisher: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(palette.secondaryForeground)
            LTRIsolatedText(domain, font: .footnote).foregroundStyle(palette.primaryForeground)
            Text(verbatim: publisher).font(.caption).foregroundStyle(palette.secondaryForeground)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var decisionButtons: some View {
        Button("Keep Previous", action: onKeepPrevious).buttonStyle(.bordered).frame(minHeight: 44)
        Button("Trust New Origin", action: onTrustNewOrigin).buttonStyle(.glassProminent).frame(minHeight: 44)
            .disabled(!comparison.digestStatus.allowsInstallation)
    }
}

struct StoreRegisteredSourceRow: View {
    let source: RegisteredSourceDescriptor
    let feed: AltSourceFeed?
    let folders: [SourceFolder]
    let isRefreshing: Bool
    let palette: VelaPalette
    let onRefresh: @MainActor () -> Void
    let onToggleFolder: @MainActor (UUID) -> Void
    let onRemove: @MainActor () -> Void

    private var isStale: Bool {
        guard let feed, let attempted = feed.lastAttemptedAt else { return false }
        guard let succeeded = feed.lastSuccessfulRefreshAt else { return true }
        return attempted > succeeded
    }

    private var assignedFolderNames: [String] {
        folders.filter { $0.sourceIDs.contains(source.id) }.map(\.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: source.displayName).font(.headline).foregroundStyle(palette.primaryForeground)
                    LTRIsolatedText(source.domain, font: .caption, isSelectable: true).foregroundStyle(palette.secondaryForeground)
                }
                Spacer(minLength: 8)
                if isStale { VelaStatusTag("Stale", systemImage: "exclamationmark.triangle", tone: .attention) }
            }

            if !assignedFolderNames.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "folder").font(.caption).foregroundStyle(palette.secondaryForeground).accessibilityHidden(true)
                    Text(assignedFolderNames.formatted()).font(.caption).foregroundStyle(palette.secondaryForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let refreshed = feed?.lastSuccessfulRefreshAt {
                HStack(spacing: 6) {
                    Text("Last updated", comment: "Label preceding a source's last successful refresh date.").font(.caption).foregroundStyle(palette.secondaryForeground)
                    Text(refreshed, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(palette.secondaryForeground)
                }
            } else if let attempted = feed?.lastAttemptedAt {
                HStack(spacing: 6) {
                    Text("Last attempt failed", comment: "Label when a source refresh failed with no prior successful refresh.").font(.caption).foregroundStyle(palette.attentionForeground)
                    Text(attempted, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(palette.secondaryForeground)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actionButtons }
                VStack(alignment: .leading, spacing: 8) { actionButtons }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button("Refresh", action: onRefresh).buttonStyle(.bordered).frame(minHeight: 44).disabled(isRefreshing)
        if !folders.isEmpty {
            Menu {
                ForEach(folders) { folder in
                    Button { onToggleFolder(folder.id) } label: {
                        if folder.sourceIDs.contains(source.id) {
                            Label(folder.name, systemImage: "checkmark")
                        } else {
                            Text(verbatim: folder.name)
                        }
                    }
                }
            } label: {
                Label("Folders", systemImage: "folder").frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
        }
        Button("Remove", role: .destructive, action: onRemove).buttonStyle(.bordered).frame(minHeight: 44)
    }
}

struct StoreFolderRow: View {
    let folder: SourceFolder
    let palette: VelaPalette
    let onRename: @MainActor () -> Void
    let onDelete: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder").foregroundStyle(palette.secondaryForeground).accessibilityHidden(true)
            Text(verbatim: folder.name).foregroundStyle(palette.primaryForeground)
            Spacer(minLength: 8)
            Text(verbatim: "\(folder.sourceIDs.count)").font(.subheadline.monospacedDigit()).foregroundStyle(palette.secondaryForeground)
            Menu {
                Button("Rename Folder", systemImage: "pencil", action: onRename)
                Button("Delete Folder", systemImage: "trash", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(Text("Folder actions for \(folder.name)", comment: "VoiceOver label for a source folder's actions menu."))
        }
    }
}

/// Compact grouped update candidate row inside Store's Updates scope.
struct StoreUpdateCandidateRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let candidate: SourceUpdateCandidate
    let iconURL: URL?
    let palette: VelaPalette
    let onReviewOrigin: @MainActor () -> Void
    let onDownloadUpdate: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) { identityContent; updatePill }
            } else {
                HStack(alignment: .center, spacing: 12) { identityContent; Spacer(minLength: 6); updatePill }
            }
            if let notes = candidate.releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                Text(verbatim: notes).font(.footnote).foregroundStyle(palette.secondaryForeground)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : 68)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var identityContent: some View {
        HStack(alignment: .center, spacing: 12) {
            StoreRemoteAppIconBadge(appName: candidate.appName, iconURL: iconURL, size: .row)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: candidate.appName).font(.headline).foregroundStyle(palette.primaryForeground)
                LTRIsolatedText("\(candidate.installedVersion) → \(candidate.availableVersion)", font: .subheadline, isSelectable: false)
                    .foregroundStyle(palette.secondaryForeground)
                Text(verbatim: candidate.sourceName).font(.caption).foregroundStyle(palette.tertiaryForeground)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var updatePill: some View {
        if candidate.requiresDomainReview {
            StoreCompactPillButton("Review Origin", tint: palette.attentionForeground, palette: palette, action: onReviewOrigin)
        } else {
            StoreCompactPillButton("Update", tint: palette.brandAccent, palette: palette, action: onDownloadUpdate)
        }
    }
}

/// Sources scope summary showing batch refresh warnings, pending domain review, and source timestamps.
struct StoreSourcesSummaryView: View {
    let coordinator: VelaAppCoordinator
    let palette: VelaPalette

    var body: some View {
        let visibleSources = coordinator.store.filteredRegisteredSources
        VStack(alignment: .leading, spacing: 12) {
            if let batch = coordinator.store.lastBatchRefreshResult, batch.failedCount > 0 {
                VelaStatusBanner(
                    verbatim: batch.summaryText,
                    message: "Previously saved catalogs remain available.",
                    tone: .attention, actionTitle: "Review Sources"
                ) { coordinator.router.activeSheet = .storeSources }
            }

            if let domainChange = coordinator.store.pendingDomainChange {
                let oldDomain = "\u{2066}\(domainChange.oldDomain)\u{2069}"
                let newDomain = "\u{2066}\(domainChange.newDomain)\u{2069}"
                VelaStatusBanner(
                    "Source domain changed",
                    message: "Review origin changes from \(oldDomain) to \(newDomain) before trusting updates.",
                    tone: .critical, actionTitle: "Compare Domains"
                ) { coordinator.router.activeSheet = .storeSources }
            }

            VelaGroupedCard(cornerRadius: 20, padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Registered Sources", comment: "Header for registered AltStore-compatible sources on Store screen.")
                            .font(.headline).foregroundStyle(palette.primaryForeground)
                        Spacer()
                        Button("Manage Sources") { coordinator.router.activeSheet = .storeSources }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(palette.brandAccent)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)

                    if visibleSources.isEmpty {
                        Divider().padding(.leading, 16)
                        Text(
                            "No HTTPS sources added yet. Add a compatible AltStore JSON feed to browse releases and version histories.",
                            comment: "Empty description when no third-party sources are registered."
                        )
                        .font(.footnote).foregroundStyle(palette.secondaryForeground)
                        .padding(16)
                    } else {
                        ForEach(visibleSources) { source in
                            let feed = coordinator.store.feedsBySourceID[source.id]
                            Divider().padding(.leading, 16)
                            AdaptiveDetailRow(verbatim: source.displayName, subtitle: "\u{2066}\(source.domain)\u{2069}") {
                                if let refreshed = feed?.lastSuccessfulRefreshAt {
                                    Text(refreshed, format: .dateTime.month().day().hour().minute())
                                        .font(.caption).foregroundStyle(palette.secondaryForeground)
                                } else {
                                    Text("Not refreshed", comment: "Status when a source has not been refreshed yet.")
                                        .font(.caption).foregroundStyle(palette.tertiaryForeground)
                                }
                            }
                            .padding(.horizontal, 16).padding(.vertical, 10)
                        }
                    }
                }
            }
        }
    }
}
