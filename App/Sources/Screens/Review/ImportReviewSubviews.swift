import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning

struct ImportIdentityHeader: View {
    let displayName: String
    let bundleIdentifier: String
    let versionText: String
    let compressedBytes: Int64
    let minimumOS: String?
    let architectures: [String]
    let isFairPlayEncrypted: Bool
    let iconImage: Image?
    let iconAccentHex: String?
    let locale: Locale

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    VelaAppIconBadge(
                        appName: displayName, image: iconImage,
                        artworkColor: iconAccentHex.flatMap(VelaRGBColor.init(hex:)), size: .header
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayName).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        LTRIsolatedText(versionText, font: .subheadline, isSelectable: false).foregroundStyle(.secondary)
                        LTRIsolatedText(bundleIdentifier, font: .caption).foregroundStyle(.secondary)
                    }
                }
                AdaptiveDetailRow("Package Size", verbatimValue: compressedBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale)))
                if let minimumOS { AdaptiveDetailRow("Minimum OS", technicalValue: minimumOS) }
                if !architectures.isEmpty { AdaptiveDetailRow("Architectures", technicalValue: architectures.joined(separator: ", ")) }
                if isFairPlayEncrypted { VelaStatusTag("FairPlay encrypted · Cannot be re-signed", tone: .critical) }
            }
        }
    }
}

struct ImportDecisionCard: View {
    let appName: String
    let selectedOutcome: IntendedOutcome
    let recommendedOutcome: IntendedOutcome
    let readiness: SigningReadinessReport?
    let summary: CapacitySummarySnapshot
    let appIDCost: AppIDCostEstimate
    let matchedIdentity: SigningIdentityRecord?
    let matchedProfile: StoredProvisioningProfile?
    let accentColor: Color?
    let activeJob: JobRecord?
    let isCommitting: Bool
    let onSelectOutcome: @MainActor (IntendedOutcome) -> Void
    let onPrimaryCommit: @MainActor () -> Void
    let onManageSlots: @MainActor () -> Void
    let onOpenRoute: @MainActor (VelaRouteTarget) -> Void
    let onExplain: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Choose How to Use \(appName)").font(.headline)

                if summary.remainingKnownSlots == 0 {
                    Text("All active device slots are in use, including Vela. Run in Vela keeps your other apps installed with separate app data.")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(recommendedSummary)
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    AdaptiveDetailRow("Device Slots", verbatimValue: summary.capacityStatusLine)
                    AdaptiveDetailRow("App IDs") {
                        Text("\(appIDCost.totalNewIDsNeeded) needed · \(appIDCost.availableQuota) available", comment: "App ID cost required vs available quota in import review.")
                            .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }

                signingReadinessSection

                if selectedOutcome == .installOnDevice {
                    VelaStatusBanner(
                        "Direct Home Screen installation requires a supported device-install route. Choose Sign & Export to produce a signed IPA now.",
                        systemImage: "info.circle", tone: .neutral
                    )
                }

                if let blocker = readiness?.blockers.first {
                    VelaStatusBanner(
                        verbatim: blocker.plainLanguageReason, message: blocker.correctiveAction,
                        tone: blocker.isHardBlocker ? .critical : .attention,
                        actionTitle: blocker.routeTarget == nil ? "Explain" : "Review"
                    ) {
                        if let route = blocker.routeTarget { onOpenRoute(route) } else { onExplain() }
                    }
                } else if readiness?.readiness == .unknown {
                    VelaStatusTag("Guest compatibility not yet verified on this device", tone: .attention)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { outcomeButtons }
                    VStack(alignment: .leading, spacing: 8) { outcomeButtons }
                }

                GestureLockedActionButton(
                    actionID: "\(selectedOutcome.rawValue):\(activeJob?.stage.rawValue ?? "ready")",
                    title: primaryActionTitle, prominence: .prominent, tint: accentColor,
                    isEnabled: !isCommitting, action: onPrimaryCommit
                )
            }
        }
    }

    private var signingReadinessSection: some View {
        let identityReady = matchedIdentity.map { $0.hasPrivateKey && $0.trustStatus == .valid && !$0.isExpired() } ?? false
        let profileReady = matchedProfile.map { !$0.info.isExpired() } ?? false

        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("Signing Readiness", comment: "Subheading for signing identity and provisioning profile match status.")
                .font(.subheadline.weight(.semibold))

            AdaptiveDetailRow("Signing Identity") {
                if let id = matchedIdentity {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(verbatim: id.commonName).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        VelaStatusTag(identityReady ? "Ready" : SigningTrustDisplay.label(id.trustStatus), tone: identityReady ? .positive : SigningTrustDisplay.tone(id.trustStatus))
                    }
                } else {
                    VelaStatusTag("Not Configured", tone: .attention)
                }
            }

            AdaptiveDetailRow("Provisioning Profile") {
                if let profile = matchedProfile {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(verbatim: profile.info.name).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        VelaStatusTag(profileReady ? "Matched" : "Expired", tone: profileReady ? .positive : .critical)
                    }
                } else {
                    VelaStatusTag("Profile Needed", tone: .attention)
                }
            }

            if !identityReady || !profileReady {
                Button {
                    onOpenRoute(.signingIdentity(fingerprint: matchedIdentity?.fingerprintSHA256))
                } label: {
                    Label("Open Signing Identities", systemImage: "key.viewfinder")
                }
                .buttonStyle(.bordered).controlSize(.small).frame(minHeight: 44)
            }
        }
    }

    private var recommendedSummary: LocalizedStringResource {
        switch recommendedOutcome {
        case .installOnDevice: "Recommended: Install on Device gives \(appName) its own Home Screen icon."
        case .runInVela: "Recommended: Run in Vela launches \(appName) with its own data container without using a device slot."
        case .signAndExport: "Recommended: Sign & Export produces a verified signed IPA without changing installed apps."
        }
    }

    @ViewBuilder
    private var outcomeButtons: some View {
        outcomeChip(.installOnDevice, title: "Install on Device")
        outcomeChip(.runInVela, title: "Run in Vela")
        outcomeChip(.signAndExport, title: "Sign & Export")
        if summary.remainingKnownSlots == 0 {
            Button("Manage Device Slots", action: onManageSlots).buttonStyle(.bordered).controlSize(.small)
        }
    }

    private func outcomeChip(_ outcome: IntendedOutcome, title: LocalizedStringResource) -> some View {
        Button { onSelectOutcome(outcome) } label: {
            Text(title).font(.footnote.weight(selectedOutcome == outcome ? .semibold : .regular))
        }
        .buttonStyle(.bordered)
        .tint(selectedOutcome == outcome ? .primary : .secondary)
        .accessibilityAddTraits(selectedOutcome == outcome ? .isSelected : [])
    }

    private var primaryActionTitle: LocalizedStringResource {
        if selectedOutcome == .installOnDevice && summary.remainingKnownSlots == 0 { return "Manage Device Slots" }
        switch selectedOutcome {
        case .installOnDevice: return "Install on Device"
        case .runInVela: return "Run in Vela"
        case .signAndExport: return "Sign & Export"
        }
    }
}

struct ImportLiveJobCard: View {
    let job: JobRecord
    let verificationNote: LocalizedStringResource?
    let signedOutcome: SignedExportOutcome?
    let onExportSignedIPA: @MainActor () -> Void
    let onCancel: @MainActor () -> Void
    let onRetryRecovery: @MainActor () -> Void
    let onOpenActivity: @MainActor () -> Void
    let onExplain: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Job Status").font(.headline)
                    Spacer()
                    Button("View Activity", action: onOpenActivity).font(.footnote.weight(.medium))
                }

                if !job.stage.isTerminal {
                    VelaProgressBadge(
                        state: .transfer(receivedBytes: job.progress.bytesCompleted, totalBytes: job.progress.totalBytes),
                        label: stageTitle(job.stage)
                    )
                } else {
                    VelaStatusTag(
                        stageTitle(job.stage),
                        tone: job.stage == .completed ? .positive : (job.stage == .failed ? .critical : .attention)
                    )
                }

                if let errorSummary = job.errorSummary, !errorSummary.isEmpty, job.stage == .failed {
                    Text(verbatim: errorSummary).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let verificationNote {
                    Text(verificationNote).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }

                if let outcome = signedOutcome, job.stage == .completed {
                    Divider()
                    AdaptiveDetailRow("Signed Targets", verbatimValue: outcome.signedTargets.count.formatted())
                    AdaptiveDetailRow("Output Digest", technicalValue: String(outcome.outputDigestSHA256.prefix(20)))
                    if !outcome.mainAppCDHashHex.isEmpty {
                        AdaptiveDetailRow("Main CDHash", technicalValue: String(outcome.mainAppCDHashHex.prefix(20)))
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { exportButtons(for: outcome) }
                        VStack(alignment: .leading, spacing: 8) { exportButtons(for: outcome) }
                    }
                }

                HStack(spacing: 10) {
                    if job.isCancellable {
                        Button("Cancel", role: .cancel, action: onCancel).buttonStyle(.bordered)
                    } else if job.stage == .restoreIncomplete {
                        Button("Retry Restore", action: onRetryRecovery).buttonStyle(.borderedProminent)
                    } else if job.stage == .checkingInstallation {
                        Button("Check Status", action: onOpenActivity).buttonStyle(.bordered)
                    }
                    Button("Explain", action: onExplain).buttonStyle(.bordered)
                }
            }
        }
    }

    @ViewBuilder
    private func exportButtons(for outcome: SignedExportOutcome) -> some View {
        Button(action: onExportSignedIPA) {
            Label("Save Signed IPA", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(.borderedProminent).frame(minHeight: 44)

        ShareLink(item: outcome.signedIPAURL) {
            Label("Share IPA", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.bordered).frame(minHeight: 44)
    }

    private func stageTitle(_ stage: JobStage) -> LocalizedStringResource {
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
        case .completed:
            switch job.outcome {
            case .installOnDevice: "Installed"
            case .runInVela: "Added to Vela"
            case .signAndExport: "Ready to Export"
            }
        case .restoreIncomplete: "Installed · Restore incomplete"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }
}

struct ReviewAppIDCostSection: View {
    let appName: String
    let estimate: AppIDCostEstimate

    var body: some View {
        Section("App ID Cost") {
            if appName.isEmpty {
                Text("This app needs \(estimate.totalNewIDsNeeded) new App ID(s) · \(estimate.availableQuota) available")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(appName) needs \(estimate.totalNewIDsNeeded) new App ID(s) · \(estimate.availableQuota) available")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VelaStatusTag(
                estimate.fitsAvailableQuota ? "Fits available App IDs" : "Exceeds available App IDs",
                tone: estimate.fitsAvailableQuota ? .positive : .attention
            )
            if let releaseDate = estimate.nextReleaseDate {
                AdaptiveDetailRow("Next Expected Release") {
                    Text(releaseDate, format: .dateTime.month().day().hour().minute())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
