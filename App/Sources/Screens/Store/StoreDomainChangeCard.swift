import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaStore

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

                LTRIsolatedText(comparison.bundleIdentifier, font: .caption)
                    .foregroundStyle(palette.secondaryForeground)

                Text(verbatim: comparison.reason)
                    .font(.footnote)
                    .foregroundStyle(palette.primaryForeground)
                    .fixedSize(horizontal: false, vertical: true)

                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        stackedOrigins
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 12) {
                                previousColumn
                                Divider()
                                newColumn
                            }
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
                                Text(verbatim: "•")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryForeground)
                                    .accessibilityHidden(true)
                                LTRIsolatedText(delta.permissionName, font: .caption, isSelectable: false)
                                    .foregroundStyle(palette.primaryForeground)
                                LTRIsolatedText("(\(delta.changeKind.rawValue))", font: .caption2, isSelectable: false)
                                    .foregroundStyle(palette.secondaryForeground)
                            }
                        }
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        decisionButtons
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        decisionButtons
                    }
                }
            }
        }
    }

    private var stackedOrigins: some View {
        VStack(alignment: .leading, spacing: 10) {
            previousColumn
            Divider()
            newColumn
        }
    }

    private var previousColumn: some View {
        originColumn(
            title: "Previous Source",
            domain: comparison.oldDomain,
            publisher: comparison.oldPublisherName
        )
    }

    private var newColumn: some View {
        originColumn(
            title: "New Source",
            domain: comparison.newDomain,
            publisher: comparison.newPublisherName
        )
    }

    private func originColumn(
        title: LocalizedStringResource,
        domain: String,
        publisher: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryForeground)
            LTRIsolatedText(domain, font: .footnote)
                .foregroundStyle(palette.primaryForeground)
            Text(verbatim: publisher)
                .font(.caption)
                .foregroundStyle(palette.secondaryForeground)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var decisionButtons: some View {
        Button("Keep Previous Source", action: onKeepPrevious)
            .buttonStyle(.bordered)
            .frame(minHeight: 44)

        Button("Trust New Origin", action: onTrustNewOrigin)
            .buttonStyle(.borderedProminent)
            .frame(minHeight: 44)
            .disabled(!comparison.digestStatus.allowsInstallation)
    }
}

/// HTTPS-validated feed fetcher backed by `URLSession.shared` and `EndpointValidator`.
struct URLSessionSourceFeedFetcher: SourceFeedFetcher {
    func fetchFeedData(from url: URL) async throws -> Data {
        _ = try EndpointValidator.validateExternalHTTPS(url)
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw VelaError.networkBlocked(
                stage: "source_fetch",
                summary: "The source server returned an unexpected response.",
                code: "SOURCE_HTTP_ERROR"
            )
        }
        return data
    }
}

struct StoreRegisteredSourceRow: View {
    let source: RegisteredSourceDescriptor
    let feed: AltSourceFeed?
    let isRefreshing: Bool
    let palette: VelaPalette
    let onRefresh: @MainActor () -> Void
    let onRemove: @MainActor () -> Void

    private var isStale: Bool {
        guard let feed, let attempted = feed.lastAttemptedAt else { return false }
        guard let succeeded = feed.lastSuccessfulRefreshAt else { return true }
        return attempted > succeeded
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: source.displayName)
                        .font(.headline)
                        .foregroundStyle(palette.primaryForeground)
                    LTRIsolatedText(source.domain, font: .caption, isSelectable: true)
                        .foregroundStyle(palette.secondaryForeground)
                }
                Spacer(minLength: 8)
                if isStale {
                    VelaStatusTag("Stale", systemImage: "exclamationmark.triangle", tone: .attention)
                }
            }

            if let refreshed = feed?.lastSuccessfulRefreshAt {
                HStack(spacing: 6) {
                    Text("Last updated", comment: "Label preceding a source's last successful refresh date.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                    Text(refreshed, format: .dateTime.month().day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                }
            } else if let attempted = feed?.lastAttemptedAt {
                HStack(spacing: 6) {
                    Text("Last attempt failed", comment: "Label when a source refresh failed with no prior successful refresh.")
                        .font(.caption)
                        .foregroundStyle(palette.attentionForeground)
                    Text(attempted, format: .dateTime.month().day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(palette.secondaryForeground)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actionButtons }
                VStack(alignment: .leading, spacing: 8) { actionButtons }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button("Refresh", action: onRefresh)
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
            .disabled(isRefreshing)

        Button("Remove", role: .destructive, action: onRemove)
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
    }
}
