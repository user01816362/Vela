import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning
import VelaStore

struct AppDetailHeaderCard: View {
    let title: String
    let versionText: String?
    let bundleIdentifier: String
    let originLine: String
    let copyKindLabel: LocalizedStringResource
    let copyKindTone: VelaStatusTone
    let iconAccentHex: String?
    let accentColor: Color?
    let actionID: String
    let actionTitle: LocalizedStringResource
    let onPrimaryAction: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    VelaAppIconBadge(
                        appName: title,
                        artworkColor: iconAccentHex.flatMap(VelaRGBColor.init(hex:)),
                        size: .header
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.title3.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if let versionText, !versionText.isEmpty {
                            LTRIsolatedText(versionText, font: .subheadline, isSelectable: false)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Unknown version")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Text(originLine)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                LTRIsolatedText(bundleIdentifier, font: .caption)
                    .foregroundStyle(.secondary)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        VelaStatusTag(copyKindLabel, tone: copyKindTone)
                        Spacer(minLength: 8)
                        GestureLockedActionButton(
                            actionID: actionID,
                            title: actionTitle,
                            prominence: .prominent,
                            tint: accentColor,
                            action: onPrimaryAction
                        )
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        VelaStatusTag(copyKindLabel, tone: copyKindTone)
                        GestureLockedActionButton(
                            actionID: actionID,
                            title: actionTitle,
                            prominence: .prominent,
                            tint: accentColor,
                            action: onPrimaryAction
                        )
                    }
                }
            }
        }
    }
}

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
            VStack(alignment: .leading, spacing: 10) {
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

                HStack(spacing: 10) {
                    if job.isCancellable {
                        Button("Cancel", role: .cancel, action: onCancel)
                            .buttonStyle(.bordered)
                    } else if job.stage == .restoreIncomplete {
                        Button("Retry Restore", action: onRetryRestore)
                            .buttonStyle(.borderedProminent)
                    } else if job.stage == .checkingInstallation {
                        Button("Check Status") {
                            onOpenJob(job.id)
                        }
                        .buttonStyle(.bordered)
                    }
                    Button("Explain", action: onExplain)
                        .buttonStyle(.bordered)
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
            Text("Needs \(needed) App ID(s), \(available) available")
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

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Details & Verification")
                    .font(.headline)

                AdaptiveDetailRow("Bundle Identifier", technicalValue: bundleIdentifier)

                if let minimumOS {
                    AdaptiveDetailRow("Minimum OS", technicalValue: minimumOS)
                }
                if let sizeBytes {
                    AdaptiveDetailRow(
                        "Package Size",
                        verbatimValue: sizeBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
                    )
                }
                if let signingTeamID {
                    AdaptiveDetailRow("Signing Team", technicalValue: signingTeamID)
                }
                if let certificateExpiry {
                    AdaptiveDetailRow("Certificate Expires") {
                        Text(certificateExpiry, format: .dateTime.year().month().day())
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                if let profileExpiry {
                    AdaptiveDetailRow("Profile Expires") {
                        Text(profileExpiry, format: .dateTime.year().month().day())
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                if let sha256Digest, !sha256Digest.isEmpty {
                    AdaptiveDetailRow("SHA-256 Digest", technicalValue: String(sha256Digest.prefix(24)))
                }
                if !extensionBundleIDs.isEmpty {
                    AdaptiveDetailRow("Extensions", verbatimValue: extensionBundleIDs.count.formatted())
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
        }
    }
}

private extension SigningBlocker {
    var stableDetailKey: String { "\(targetName)::\(failedCheck)" }
}

private extension SourceAppPermission {
    var stablePermissionKey: String { "\(type)::\(name)" }
}
