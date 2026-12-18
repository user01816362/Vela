import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning
import VelaStore

struct AppDetailChangesCard: View {
    let installedVersion: String?
    let latestVersion: String?
    let releaseChannel: String
    let releaseNotes: String?

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("What Changed")
                    .font(.headline)

                if let installedVersion, let latestVersion, installedVersion != latestVersion {
                    LTRIsolatedText("\(installedVersion) → \(latestVersion)", font: .subheadline)
                }

                AdaptiveDetailRow("Release Channel", verbatimValue: releaseChannel)

                if let releaseNotes, !releaseNotes.isEmpty {
                    Text(releaseNotes)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct AppDetailHelpCard: View {
    let onAskAboutApp: @MainActor () -> Void
    let onReviewOptions: (@MainActor () -> Void)?

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                Button(action: onAskAboutApp) {
                    Label("Ask about this app", systemImage: "questionmark.bubble")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)

                if let onReviewOptions {
                    Button(action: onReviewOptions) {
                        Label("Review Options", systemImage: "slider.horizontal.3")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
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
            VelaStatusBanner(
                "Opens outside Vela",
                message: "\(explanation)",
                tone: .neutral
            )

        case .blocked(let error, _):
            VelaStatusBanner(
                verbatim: error.userSummary,
                message: error.correctiveAction,
                tone: .attention
            )
        }
    }
}

struct StoreVersionHistoryCard: View {
    let versions: [SourceVersionEntry]

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Source Versions")
                    .font(.headline)

                ForEach(versions.prefix(5), id: \.stableVersionKey) { entry in
                    AdaptiveDetailRow(
                        verbatim: "\u{2066}\(entry.displayVersionWithBuild)\u{2069}",
                        verbatimValue: "\u{2066}\(entry.channel)\u{2069}",
                        subtitle: entry.minOSVersion.map { "\u{2066}iOS \($0)+\u{2069}" }
                    )
                }
            }
        }
    }
}

extension AppDetailScreen {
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
        if let domain = origin.sourceDomain {
            return "\u{2066}\(domain)\u{2069}"
        }
        return origin.publisherName ?? "\u{2066}\(origin.kind.rawValue)\u{2069}"
    }
}

private extension SourceVersionEntry {
    var stableVersionKey: String { "\(version)::\(buildVersion ?? "none")::\(channel)" }
}
