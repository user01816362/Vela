import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaSigning

struct ImportIdentityHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let displayName: String
    let versionText: String
    let compressedBytes: Int64
    let extensionCount: Int
    let hasCustomOptions: Bool
    let iconImage: Image?
    let iconAccentHex: String?
    let locale: Locale
    let onCustomize: @MainActor () -> Void

    var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)
        let shape = ConcentricRectangle(corners: .concentric(minimum: 20))
        let showsShadow = !palette.isDark && !reduceTransparency && colorSchemeContrast != .increased
        let strokeWidth: CGFloat = colorSchemeContrast == .increased ? 1.0 : (palette.isDark ? 0.5 : 0.0)

        VStack(alignment: .leading, spacing: 10) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) { identityCore(palette: palette); customizeButton }
            } else {
                HStack(alignment: .center, spacing: 12) { identityCore(palette: palette); Spacer(minLength: 6); customizeButton }
            }
            if hasCustomOptions {
                VelaStatusTag("Custom signing options active", systemImage: "slider.horizontal.3", tone: .attention)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        .background(palette.groupedSurface, in: shape)
        .overlay { shape.stroke(palette.cardBorderColor(for: colorSchemeContrast), lineWidth: strokeWidth) }
        .shadow(color: showsShadow ? Color(.sRGB, white: 0.0, opacity: 0.04) : .clear, radius: 10, x: 0, y: 3)
    }

    private func identityCore(palette: VelaPalette) -> some View {
        let sizeText = compressedBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
        return HStack(alignment: .center, spacing: 14) {
            VelaAppIconBadge(appName: displayName, image: iconImage, artworkColor: iconAccentHex.flatMap(VelaRGBColor.init(hex:)), size: .card)
            VStack(alignment: .leading, spacing: 3) {
                Text(displayName).font(.title3.bold()).foregroundStyle(palette.primaryForeground).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: "\u{2066}\(versionText)\u{2069} · \(sizeText)")
                    .font(.footnote.monospacedDigit()).foregroundStyle(palette.secondaryForeground).fixedSize(horizontal: false, vertical: true)
                if extensionCount > 0 {
                    Text("Extensions: \(extensionCount)", comment: "Compact extension count shown in the Import Review hero header.")
                        .font(.caption.monospacedDigit()).foregroundStyle(palette.tertiaryForeground)
                }
            }
        }
    }

    private var customizeButton: some View {
        Button(action: onCustomize) {
            Text("Customize", comment: "Button in the Import Review header opening custom app identity, icon, and extension options.").font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small).frame(minHeight: 44)
    }
}

struct ImportModeSelectionSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let appName: String
    let selectedOutcome: IntendedOutcome
    let recommendedOutcome: IntendedOutcome
    let readinessByOutcome: [IntendedOutcome: SigningReadinessReport]
    let summary: CapacitySummarySnapshot
    let identityReady: Bool
    let profileReady: Bool
    let onSelectOutcome: @MainActor (IntendedOutcome) -> Void
    let onManageSlots: @MainActor () -> Void

    private static let orderedOutcomes: [IntendedOutcome] = [.signAndExport, .installOnDevice, .runInVela]

    var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose How to Use \(appName)").font(.headline).foregroundStyle(palette.primaryForeground).padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
            ForEach(Self.orderedOutcomes, id: \.self) { modeCard(for: $0, palette: palette) }
            if summary.remainingKnownSlots == 0 {
                Button(action: onManageSlots) {
                    Label("Manage Device Slots", systemImage: "square.grid.3x1.below.line.grid.1x2").font(.subheadline.weight(.medium))
                }
                .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small).frame(minHeight: 44)
            }
        }
    }

    private func modeCard(for outcome: IntendedOutcome, palette: VelaPalette) -> some View {
        let isSelected = selectedOutcome == outcome
        let meta = modeMetadata(for: outcome)
        let status = readinessIndicator(for: outcome, palette: palette)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let strokeColor = isSelected ? palette.brandAccent : palette.cardBorderColor(for: colorSchemeContrast)
        let strokeWidth: CGFloat = isSelected ? 1.5 : (colorSchemeContrast == .increased ? 1.0 : (palette.isDark ? 0.5 : 0.0))

        return Button { onSelectOutcome(outcome) } label: {
            HStack(alignment: .center, spacing: 12) {
                VelaSettingsIconBadge(systemImage: meta.symbol, color: meta.color)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(meta.title).font(.headline).foregroundStyle(palette.primaryForeground)
                        if outcome == recommendedOutcome {
                            Text("Recommended", comment: "Short badge highlighting the recommended destination mode in Import Review.")
                                .font(.caption2.weight(.semibold)).foregroundStyle(palette.brandAccent)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(palette.brandAccent.opacity(palette.isDark ? 0.22 : 0.12), in: Capsule(style: .continuous))
                        }
                    }
                    Text(meta.subtitle).font(.footnote).foregroundStyle(palette.secondaryForeground).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 5) {
                        Circle().fill(status.color).frame(width: 7, height: 7).accessibilityHidden(true)
                        Text(status.label).font(.caption.weight(.medium)).foregroundStyle(status.color)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3.weight(.semibold)).foregroundStyle(isSelected ? palette.brandAccent : palette.tertiaryForeground).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(14)
            .background(palette.groupedSurface, in: shape)
            .overlay { shape.strokeBorder(strokeColor, lineWidth: strokeWidth) }
            .contentShape(shape)
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func modeMetadata(for outcome: IntendedOutcome) -> (symbol: String, color: Color, title: LocalizedStringResource, subtitle: LocalizedStringResource) {
        switch outcome {
        case .signAndExport:
            return ("checkmark.seal.fill", .blue, "Sign & Export", LocalizedStringResource("Produce a verified signed IPA without changing installed apps.", comment: "Subtitle on the Sign & Export destination card in Import Review."))
        case .installOnDevice:
            return ("iphone.and.arrow.forward", .indigo, "Install on Device", LocalizedStringResource("Give this app its own Home Screen icon via a device-install route.", comment: "Subtitle on the Install on Device destination card in Import Review."))
        case .runInVela:
            return ("square.stack.3d.forward.dottedline", .teal, "Run in Vela", LocalizedStringResource("Launch inside Vela with its own data container and no slot cost.", comment: "Subtitle on the Run in Vela destination card in Import Review."))
        }
    }

    private func readinessIndicator(for outcome: IntendedOutcome, palette: VelaPalette) -> (label: LocalizedStringResource, color: Color) {
        let setupLabel = LocalizedStringResource("Setup Needed", comment: "Short readiness indicator on a destination card when signing credentials or setup are incomplete.")
        switch outcome {
        case .signAndExport:
            return (identityReady && profileReady) ? ("Ready", palette.positiveForeground) : (setupLabel, palette.attentionForeground)
        case .installOnDevice:
            if summary.remainingKnownSlots == 0 {
                return (LocalizedStringResource("Slots Full", comment: "Short readiness indicator on the Install on Device card when all active device slots are occupied."), palette.attentionForeground)
            }
            return (readinessByOutcome[outcome]?.blockers.isEmpty == false || !identityReady) ? (setupLabel, palette.attentionForeground) : ("Ready", palette.positiveForeground)
        case .runInVela:
            return readinessByOutcome[outcome]?.readiness == .unknown
                ? ("Guest compatibility not yet verified on this device", palette.attentionForeground)
                : ("Ready", palette.positiveForeground)
        }
    }
}

struct ImportSigningReadinessCard: View {
    let summary: CapacitySummarySnapshot
    let appIDCost: AppIDCostEstimate
    let matchedIdentity: SigningIdentityRecord?
    let matchedProfile: StoredProvisioningProfile?
    let identityReady: Bool
    let profileReady: Bool
    let onOpenSigningIdentities: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text("Signing & Capacity", comment: "Card heading for signing identity, provisioning profile, and slot/App ID readiness in Import Review.").font(.headline)
                    Spacer()
                    if !identityReady || !profileReady {
                        Button("Signing Identities", action: onOpenSigningIdentities).font(.subheadline.weight(.semibold))
                    }
                }
                AdaptiveDetailRow("Signing Identity") {
                    if let id = matchedIdentity {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(verbatim: id.commonName).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            VelaStatusTag(identityReady ? "Ready" : SigningTrustDisplay.label(id.trustStatus), tone: identityReady ? .positive : SigningTrustDisplay.tone(id.trustStatus))
                        }
                    } else { VelaStatusTag("Not Configured", tone: .attention) }
                }
                Divider()
                AdaptiveDetailRow("Provisioning Profile") {
                    if let profile = matchedProfile {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(verbatim: profile.info.name).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            VelaStatusTag(profileReady ? "Matched" : "Expired", tone: profileReady ? .positive : .critical)
                        }
                    } else { VelaStatusTag("Profile Needed", tone: .attention) }
                }
                Divider()
                AdaptiveDetailRow("Device Slots", verbatimValue: summary.capacityStatusLine)
                AdaptiveDetailRow("App IDs") {
                    Text("\(appIDCost.totalNewIDsNeeded) needed · \(appIDCost.availableQuota) available", comment: "App ID cost required vs available quota in import review.")
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ImportLiveJobCard: View {
    let job: JobRecord
    let verificationNote: LocalizedStringResource?
    let signedOutcome: SignedExportOutcome?
    let onCancel: @MainActor () -> Void
    let onRetryRecovery: @MainActor () -> Void
    let onOpenActivity: @MainActor () -> Void
    let onExplain: @MainActor () -> Void

    var body: some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Job Status").font(.headline); Spacer()
                    Button("View Activity", action: onOpenActivity).font(.footnote.weight(.semibold))
                }
                if !job.stage.isTerminal {
                    VelaProgressBadge(state: .transfer(receivedBytes: job.progress.bytesCompleted, totalBytes: job.progress.totalBytes), label: stageTitle(job.stage))
                } else {
                    VelaStatusTag(stageTitle(job.stage), tone: job.stage == .completed ? .positive : (job.stage == .failed ? .critical : .attention))
                }
                if let errorSummary = job.errorSummary, !errorSummary.isEmpty, job.stage == .failed {
                    Text(verbatim: errorSummary).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let verificationNote { Text(verificationNote).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if let outcome = signedOutcome, job.stage == .completed {
                    Divider()
                    AdaptiveDetailRow("Signed Targets", verbatimValue: outcome.signedTargets.count.formatted())
                    AdaptiveDetailRow("Output Digest", technicalValue: String(outcome.outputDigestSHA256.prefix(20)))
                    if !outcome.mainAppCDHashHex.isEmpty { AdaptiveDetailRow("Main CDHash", technicalValue: String(outcome.mainAppCDHashHex.prefix(20))) }
                }
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        if job.isCancellable {
                            Button("Cancel", role: .cancel, action: onCancel).buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                        } else if job.stage == .restoreIncomplete {
                            Button("Retry Restore", action: onRetryRecovery).buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.small)
                        } else if job.stage == .checkingInstallation {
                            Button("Check Status", action: onOpenActivity).buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                        }
                        Button("Explain", action: onExplain).buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                    }
                }
            }
        }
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
        case .completed: job.outcome == .installOnDevice ? "Installed" : (job.outcome == .runInVela ? "Added to Vela" : "Ready to Export")
        case .restoreIncomplete: "Installed · Restore incomplete"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }
}

struct ImportReviewBottomDock: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let selectedOutcome: IntendedOutcome
    let remainingKnownSlots: Int
    let activeJob: JobRecord?
    let signedOutcome: SignedExportOutcome?
    let accentColor: Color?
    let isCommitting: Bool
    let isEncrypted: Bool
    let onCommit: @MainActor () -> Void
    let onExportSignedIPA: @MainActor () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            if let outcome = signedOutcome, activeJob?.stage == .completed {
                if dynamicTypeSize.isAccessibilitySize { VStack(spacing: 8) { exportButtons(for: outcome) } }
                else { HStack(spacing: 10) { exportButtons(for: outcome) } }
            } else {
                HStack(spacing: 10) {
                    if isCommitting { ProgressView().controlSize(.small) }
                    GestureLockedActionButton(
                        actionID: "\(selectedOutcome.rawValue):\(activeJob?.stage.rawValue ?? "ready")",
                        title: primaryActionTitle, prominence: .prominent, tint: accentColor,
                        isEnabled: !isCommitting && !isEncrypted, action: onCommit
                    )
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12).frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func exportButtons(for outcome: SignedExportOutcome) -> some View {
        Button(action: onExportSignedIPA) {
            Label("Save Signed IPA", systemImage: "square.and.arrow.down").font(.headline).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.large).frame(minHeight: 44)
        ShareLink(item: outcome.signedIPAURL) {
            Label("Share IPA", systemImage: "square.and.arrow.up").font(.headline).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large).frame(minHeight: 44)
    }

    private var primaryActionTitle: LocalizedStringResource {
        if selectedOutcome == .installOnDevice && remainingKnownSlots == 0 { return "Manage Device Slots" }
        return switch selectedOutcome { case .installOnDevice: "Install on Device"; case .runInVela: "Run in Vela"; case .signAndExport: "Sign & Export" }
    }
}

struct ReviewAppIDCostSection: View {
    let appName: String
    let estimate: AppIDCostEstimate
    var body: some View {
        Section("App ID Cost") {
            if appName.isEmpty {
                Text("This app needs \(estimate.totalNewIDsNeeded) new App ID(s) · \(estimate.availableQuota) available").font(.subheadline).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(appName) needs \(estimate.totalNewIDsNeeded) new App ID(s) · \(estimate.availableQuota) available").font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            VelaStatusTag(estimate.fitsAvailableQuota ? "Fits available App IDs" : "Exceeds available App IDs", tone: estimate.fitsAvailableQuota ? .positive : .attention)
            if let releaseDate = estimate.nextReleaseDate {
                AdaptiveDetailRow("Next Expected Release") { Text(releaseDate, format: .dateTime.month().day().hour().minute()).font(.subheadline).foregroundStyle(.secondary) }
            }
        }
    }
}
