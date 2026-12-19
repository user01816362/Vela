import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning
import VelaStore

struct AppDetailDecisionSection: View {
    let readiness: SigningReadinessReport
    let onRoute: @MainActor (VelaRouteTarget) -> Void
    let onExplain: @MainActor () -> Void

    var body: some View {
        if !readiness.blockers.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(readiness.blockers, id: \.stableDetailKey) { blocker in
                    VelaStatusBanner(
                        verbatim: blocker.plainLanguageReason,
                        message: blocker.correctiveAction,
                        tone: blocker.isHardBlocker ? .critical : .attention,
                        actionTitle: blocker.routeTarget == nil ? "Explain" : "Review"
                    ) {
                        if let target = blocker.routeTarget {
                            onRoute(target)
                        } else {
                            onExplain()
                        }
                    }
                }
            }
        }
    }
}

struct AppDetailJobSection: View {
    let job: JobRecord
    let accentColor: Color?
    @Binding var showTechnicalError: Bool
    let onCancel: @MainActor () -> Void
    let onOpenJob: @MainActor (UUID) -> Void
    let onRetryRestore: @MainActor () -> Void
    let onExplain: @MainActor () -> Void

    var body: some View {
        let progress = VelaProgressState.transfer(
            receivedBytes: job.progress.bytesCompleted,
            totalBytes: job.progress.totalBytes
        )

        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Current Activity")
                        .font(.headline)
                    Spacer()
                    Button("View Queue") {
                        onOpenJob(job.id)
                    }
                    .font(.footnote.weight(.medium))
                }

                if !job.stage.isTerminal {
                    VelaProgressBadge(state: progress, label: jobStageLabel(job.stage), tint: accentColor)
                } else if job.stage == .restoreIncomplete {
                    VelaStatusTag("Installed · Restore incomplete", tone: .attention)
                }

                waitReasonView

                if let errorSummary = job.errorSummary, !errorSummary.isEmpty {
                    Text(errorSummary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    DisclosureGroup("Technical Details", isExpanded: $showTechnicalError) {
                        LTRIsolatedText(
                            "\(job.stage.rawValue) · \(job.errorCategory?.rawValue ?? "none")",
                            font: .caption
                        )
                    }
                    .font(.footnote)
                }

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        if job.isCancellable {
                            Button("Cancel", role: .cancel, action: onCancel)
                                .buttonStyle(.glass)
                        } else if job.stage == .restoreIncomplete {
                            Button("Retry Restore", action: onRetryRestore)
                                .buttonStyle(.glassProminent)
                        } else if job.stage == .checkingInstallation {
                            Button("Check Status") {
                                onOpenJob(job.id)
                            }
                            .buttonStyle(.glass)
                        }
                        Button("Explain", action: onExplain)
                            .buttonStyle(.glass)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var waitReasonView: some View {
        switch job.waitReason {
        case .queuePosition(let count) where count > 0:
            Text("Waiting behind \(count) app(s)")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .waitingForSlot(let holderName, let holderJobID):
            HStack(spacing: 6) {
                Text("Waiting for slot held by \(holderName)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let holderJobID {
                    Button("Inspect") { onOpenJob(holderJobID) }
                        .font(.caption.weight(.semibold))
                }
            }
        case .waitingForAppIDs(let needed, let available):
            Text("Needs \(needed) App IDs · \(available) available")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .waitingForNetwork:
            Text("Waiting for network connection")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .waitingForKey:
            Text("Waiting for signing key")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .waitingForReconciliation:
            Text("Checking installation state on this device")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .queuePosition, .none:
            EmptyView()
        }
    }

    private func jobStageLabel(_ stage: JobStage) -> LocalizedStringResource {
        switch stage {
        case .queued: "Queued"
        case .downloading: "Downloading"
        case .verifying: "Verifying package"
        case .preparing: "Preparing"
        case .signing: "Signing"
        case .sendingToDevice: "Sending to device"
        case .checkingInstallation: "Checking installation"
        case .backingUp: "Backing up"
        case .restoringData: "Restoring data"
        case .completed: "Completed"
        case .restoreIncomplete: "Installed · Restore incomplete"
        case .failed: "Needs attention"
        case .cancelled: "Cancelled"
        }
    }
}

struct AppDetailMetadataCard: View {
    @Environment(\.locale) private var locale

    @State private var isTechnicalExpanded: Bool = false

    let developerOrSource: String?
    let versionDisplay: String?
    let bundleIdentifier: String
    let minimumOS: String?
    let sizeBytes: Int64?
    let sha256Digest: String?
    let signingTeamID: String?
    let certificateExpiry: Date?
    let profileExpiry: Date?
    let extensionBundleIDs: [String]
    let declaredPermissions: [SourceAppPermission]
    let sourcePrivacyText: String?

    init(
        developerOrSource: String? = nil,
        versionDisplay: String? = nil,
        bundleIdentifier: String,
        minimumOS: String?,
        sizeBytes: Int64?,
        sha256Digest: String?,
        signingTeamID: String?,
        certificateExpiry: Date?,
        profileExpiry: Date?,
        extensionBundleIDs: [String],
        declaredPermissions: [SourceAppPermission],
        sourcePrivacyText: String?
    ) {
        self.developerOrSource = developerOrSource
        self.versionDisplay = versionDisplay
        self.bundleIdentifier = bundleIdentifier
        self.minimumOS = minimumOS
        self.sizeBytes = sizeBytes
        self.sha256Digest = sha256Digest
        self.signingTeamID = signingTeamID
        self.certificateExpiry = certificateExpiry
        self.profileExpiry = profileExpiry
        self.extensionBundleIDs = extensionBundleIDs
        self.declaredPermissions = declaredPermissions
        self.sourcePrivacyText = sourcePrivacyText
    }

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Information", comment: "Section heading for scannable app metadata on App Detail.")
                    .font(.headline)

                if let developerOrSource, !developerOrSource.isEmpty {
                    AdaptiveDetailRow("Source", verbatimValue: developerOrSource)
                }
                if let versionDisplay, !versionDisplay.isEmpty {
                    AdaptiveDetailRow("Version", technicalValue: versionDisplay)
                }
                if let sizeBytes, sizeBytes > 0 {
                    AdaptiveDetailRow(
                        "Package Size",
                        verbatimValue: sizeBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
                    )
                }
                if let minimumOS, !minimumOS.isEmpty {
                    AdaptiveDetailRow("Minimum OS", technicalValue: minimumOS)
                }
                if let certificateExpiry {
                    AdaptiveDetailRow("Certificate Expires") {
                        Text(certificateExpiry, format: .dateTime.year().month().day())
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if let profileExpiry {
                    AdaptiveDetailRow("Profile Expires") {
                        Text(profileExpiry, format: .dateTime.year().month().day())
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                DisclosureGroup(isExpanded: $isTechnicalExpanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        AdaptiveDetailRow("Bundle Identifier", technicalValue: bundleIdentifier)

                        if let signingTeamID, !signingTeamID.isEmpty {
                            AdaptiveDetailRow("Signing Team", technicalValue: signingTeamID)
                        }
                        if let sha256Digest, !sha256Digest.isEmpty {
                            AdaptiveDetailRow("SHA-256 Digest", technicalValue: String(sha256Digest.prefix(24)))
                        }
                        if !extensionBundleIDs.isEmpty {
                            AdaptiveDetailRow(
                                "Embedded Extensions",
                                verbatimValue: extensionBundleIDs.count.formatted(.number.locale(locale))
                            )
                            ForEach(extensionBundleIDs, id: \.self) { extID in
                                LTRIsolatedText(extID, font: .caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !declaredPermissions.isEmpty {
                            Divider()
                            Text("Permissions Declared by Source")
                                .font(.subheadline.weight(.semibold))
                            ForEach(declaredPermissions, id: \.stablePermissionKey) { permission in
                                AdaptiveDetailRow(
                                    verbatim: "\u{2066}\(permission.name)\u{2069}",
                                    verbatimValue: "\u{2066}\(permission.type)\u{2069}",
                                    subtitle: permission.usageDescription
                                )
                            }
                        }
                        if let sourcePrivacyText, !sourcePrivacyText.isEmpty {
                            Text(sourcePrivacyText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text(
                        "Technical & Verification Details",
                        comment: "Disclosure group label hiding raw bundle ID, SHA-256, signing team, extensions, and permissions."
                    )
                    .font(.subheadline.weight(.medium))
                }
            }
        }
    }
}

private extension SigningBlocker {
    var stableDetailKey: String { "\(targetName)::\(failedCheck)" }
}

private extension SourceAppPermission {
    var stablePermissionKey: String { "\(type)::\(name)" }
}

extension AppDetailScreen {
    @ViewBuilder
    func libraryToolbarMenu(
        record: AppRecord,
        activeJob: JobRecord?,
        preferInspector: Bool,
        onRequestRemove: @escaping @MainActor () -> Void
    ) -> some View {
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
                coordinator.openContextualHelp(appID: record.id, jobID: activeJob?.id, preferInspector: preferInspector)
            }
            Button("Support Report", systemImage: "doc.text.magnifyingglass") {
                coordinator.buildSupportReport(for: activeJob?.id)
            }
            if !record.isHostApp {
                Divider()
                Button(record.isHidden ? "Unhide App" : "Hide App", systemImage: record.isHidden ? "eye" : "eye.slash") {
                    Task { await coordinator.toggleHiddenState(for: record.id) }
                }
                Button("Remove from Vela", systemImage: "trash", role: .destructive, action: onRequestRemove)
            }
        }
    }
}
