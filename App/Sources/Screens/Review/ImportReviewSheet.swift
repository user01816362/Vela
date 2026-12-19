import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem
import VelaGuests
import VelaSigning

struct ImportReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale

    @State private var isAdvancedExpanded = false
    @State private var isReviewOptionsPresented = false
    @State private var activeJobID: UUID?
    @State private var isCommitting = false
    @State private var verificationResultNote: LocalizedStringResource?
    @State private var extractedIconPNGData: Data?
    @State private var extractedAccentHex: String?
    @State private var customIconPNGData: Data?
    @State private var customAccentHex: String?
    @State private var matchedProfile: StoredProvisioningProfile?
    @State private var signedExportOutcome: SignedExportOutcome?
    @State private var exportDocument: VelaSignedIPADocument?
    @State private var isFileExporterPresented = false

    let coordinator: VelaAppCoordinator
    let stagingID: UUID

    var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)

        NavigationStack {
            Group {
                if let staged = coordinator.activity.stagedImports[stagingID] {
                    reviewContent(for: staged, palette: palette)
                } else {
                    VelaEmptyStateView(
                        "Package no longer staged", systemImage: "doc.zipper",
                        description: "Import the IPA again from Library or Store to review signing options."
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { palette.groupedBackground.ignoresSafeArea() }
                }
            }
            .navigationTitle("Review App")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .navigationDestination(isPresented: $isReviewOptionsPresented) {
                ReviewOptionsSheet(
                    coordinator: coordinator, appID: stagingID, isEmbeddedInNavigationStack: true,
                    customIconPNGData: $customIconPNGData, originalIconPNGData: extractedIconPNGData
                )
            }
        }
        .fileExporter(
            isPresented: $isFileExporterPresented, document: exportDocument,
            contentType: VelaSignedIPADocument.ipaContentType,
            defaultFilename: signedExportOutcome?.suggestedFilename ?? "SignedApp.ipa"
        ) { result in
            if case .success = result {
                verificationResultNote = "Signed IPA exported successfully. Your original IPA remains untouched."
            } else {
                verificationResultNote = "Export did not complete. You can save or share the signed IPA again below."
            }
        }
    }

    private func reviewContent(for staged: StagedImportContext, palette: VelaPalette) -> some View {
        let report = staged.packageReport
        let displayName = staged.customization.customDisplayName ?? report.displayName
        let effectiveBundleID = staged.customization.customBundleIdentifier ?? report.bundleIdentifier
        let selectedOutcome = staged.selectedOutcome
        let readiness = staged.readinessByOutcome[selectedOutcome]
        let activeJob = activeJobID.flatMap { coordinator.activity.job(id: $0) }
        let summary = coordinator.activity.capacitySummary
        let extensionDescriptors = makeExtensionDescriptors(for: staged)
        let selectedExtensionCount = extensionDescriptors.filter(\.isSelected).count
        let appIDCost = coordinator.capacityPlanner.recomputeAppIDCost(
            mainBundleID: effectiveBundleID, selectedExtensions: extensionDescriptors,
            existingAppIDs: coordinator.existingRegisteredAppIDs(), quota: summary.appIDQuota
        )
        let activeIdentity = coordinator.signingIdentities.first
        let identityReady = activeIdentity.map { $0.hasPrivateKey && $0.trustStatus == .valid && !$0.isExpired() } ?? false
        let profileReady = matchedProfile.map { !$0.info.isExpired() } ?? false
        let activeIconImage = AppIconCache.shared.image(fromPNGData: customIconPNGData ?? extractedIconPNGData)
        let activeAccentHex = customAccentHex ?? extractedAccentHex
        let resolvedTint = ArtworkTintResolver().resolveAdapted(
            artworkColor: activeAccentHex.flatMap(VelaRGBColor.init(hex:)), colorScheme: colorScheme, contrast: colorSchemeContrast
        )
        let accentColor: Color? = resolvedTint.usedFallback ? nil : resolvedTint.color
        let matchTaskKey = "\(effectiveBundleID)::\(coordinator.storedProvisioningProfiles.count)::\(activeIdentity?.fingerprintSHA256 ?? "")"

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ImportIdentityHeader(
                    displayName: displayName, versionText: versionDisplay(for: report),
                    compressedBytes: report.compressedFileBytes, extensionCount: selectedExtensionCount,
                    hasCustomOptions: staged.customization.hasModifications || customIconPNGData != nil,
                    iconImage: activeIconImage, iconAccentHex: activeAccentHex, locale: locale,
                    onCustomize: { isReviewOptionsPresented = true }
                )
                if report.isFairPlayEncrypted {
                    VelaStatusBanner(
                        LocalizedStringResource("FairPlay Encrypted", comment: "Banner title in Import Review when an IPA binary has FairPlay DRM encryption."),
                        message: LocalizedStringResource("FairPlay-encrypted App Store binaries cannot be re-signed by Vela.", comment: "Banner message in Import Review explaining why FairPlay-encrypted binaries are blocked."),
                        systemImage: "lock.slash.fill", tone: .critical
                    )
                }
                if let blocker = readiness?.blockers.first {
                    VelaStatusBanner(
                        verbatim: blocker.plainLanguageReason, message: blocker.correctiveAction,
                        tone: blocker.isHardBlocker ? .critical : .attention,
                        actionTitle: blocker.routeTarget == nil ? "Explain" : "Review"
                    ) {
                        if let route = blocker.routeTarget { coordinator.router.open(route, preferInspector: horizontalSizeClass != .compact) }
                        else { coordinator.openContextualHelp(appID: nil, jobID: activeJob?.id, preferInspector: horizontalSizeClass != .compact) }
                    }
                }
                ImportModeSelectionSection(
                    appName: displayName, selectedOutcome: selectedOutcome, recommendedOutcome: staged.recommendedOutcome,
                    readinessByOutcome: staged.readinessByOutcome, summary: summary,
                    identityReady: identityReady, profileReady: profileReady,
                    onSelectOutcome: { updateSelectedOutcome($0, for: staged) },
                    onManageSlots: { coordinator.router.open(.fullCapacity(forJobID: activeJob?.id)) }
                )
                if selectedOutcome == .installOnDevice {
                    VelaStatusBanner(
                        LocalizedStringResource("Home Screen Installation Route Required", comment: "Banner title in Import Review explaining that direct Home Screen installation requires a supported device-install route."),
                        message: "Direct Home Screen installation requires a supported device-install route. Choose Sign & Export to produce a signed IPA now.",
                        systemImage: "info.circle", tone: .neutral
                    )
                }
                ImportSigningReadinessCard(
                    summary: summary, appIDCost: appIDCost, matchedIdentity: activeIdentity, matchedProfile: matchedProfile,
                    identityReady: identityReady, profileReady: profileReady,
                    onOpenSigningIdentities: { coordinator.router.open(.signingIdentity(fingerprint: activeIdentity?.fingerprintSHA256), preferInspector: horizontalSizeClass != .compact) }
                )
                if let activeJob {
                    ImportLiveJobCard(
                        job: activeJob, verificationNote: verificationResultNote, signedOutcome: signedExportOutcome,
                        onCancel: { cancelJob(activeJob) }, onRetryRecovery: { retryRecovery(for: activeJob) },
                        onOpenActivity: { coordinator.router.open(.job(jobID: activeJob.id, accountScope: activeJob.accountID)) },
                        onExplain: { coordinator.openContextualHelp(appID: activeJob.appID, jobID: activeJob.id, preferInspector: horizontalSizeClass != .compact) }
                    )
                }
                advancedCard(report: report, effectiveBundleID: effectiveBundleID, extensionCount: selectedExtensionCount)
            }
            .padding(16)
        }
        .background { palette.groupedBackground.ignoresSafeArea() }
        .velaScrollEdgeFade()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ImportReviewBottomDock(
                selectedOutcome: selectedOutcome, remainingKnownSlots: summary.remainingKnownSlots,
                activeJob: activeJob, signedOutcome: signedExportOutcome, accentColor: accentColor,
                isCommitting: isCommitting, isEncrypted: report.isFairPlayEncrypted,
                onCommit: { commitOutcome(for: staged, readiness: readiness) },
                onExportSignedIPA: { presentFileExporter() }
            )
        }
        .task(id: staged.id) { await loadInitialReviewAssets(for: staged) }
        .task(id: matchTaskKey) { matchedProfile = await coordinator.matchingProvisioningProfile(forBundleID: effectiveBundleID, identity: activeIdentity) }
        .onChange(of: customIconPNGData) { _, newValue in
            coordinator.setStagedCustomIconPNGData(newValue, for: stagingID)
            customAccentHex = newValue.flatMap { ArtworkColorExtractor().extractDominantHex(from: $0) }
        }
    }

    private func advancedCard(report: IPAPackageReport, effectiveBundleID: String, extensionCount: Int) -> some View {
        VelaGroupedCard {
            DisclosureGroup("Advanced", isExpanded: $isAdvancedExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    AdaptiveDetailRow("Bundle Identifier", technicalValue: effectiveBundleID)
                    if let minimumOS = report.minimumOSVersion { AdaptiveDetailRow("Minimum OS", technicalValue: minimumOS) }
                    if !report.machOInspection.architectures.isEmpty { AdaptiveDetailRow("Architectures", technicalValue: report.machOInspection.architectures.joined(separator: ", ")) }
                    AdaptiveDetailRow("Extensions Included", verbatimValue: extensionCount.formatted())
                    AdaptiveDetailRow("SHA-256 Digest", technicalValue: String(report.sha256Digest.prefix(24)))
                    Button { isReviewOptionsPresented = true } label: {
                        Label("Edit Identity & Extensions", systemImage: "slider.horizontal.3").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small).frame(minHeight: 44)
                }
                .padding(.top, 8)
            }
        }
    }

    private func loadInitialReviewAssets(for staged: StagedImportContext) async {
        _ = await coordinator.loadStoredProvisioningProfiles()
        if customIconPNGData == nil, let savedCustom = coordinator.stagedCustomIconPNGData(for: staged.id) {
            customIconPNGData = savedCustom
            customAccentHex = ArtworkColorExtractor().extractDominantHex(from: savedCustom)
        }
        if extractedIconPNGData == nil {
            let sourceURL = staged.fileURL
            let preview = await Task.detached(priority: .userInitiated) { AppIconCache.extractIconPreview(from: sourceURL) }.value
            extractedIconPNGData = preview.pngData
            extractedAccentHex = preview.accentHex
        }
    }

    private func versionDisplay(for report: IPAPackageReport) -> String {
        report.buildNumber.flatMap { $0.isEmpty ? nil : "\(report.marketingVersion) (\($0))" } ?? report.marketingVersion
    }

    private func makeExtensionDescriptors(for staged: StagedImportContext) -> [ExtensionDescriptor] {
        staged.packageReport.embeddedExtensionBundleIDs.map { extID in
            let name = extID.split(separator: ".").last.map(String.init) ?? extID
            return ExtensionDescriptor(bundleIdentifier: extID, displayName: name, isOptional: true, isSelected: !staged.customization.removedExtensionBundleIDs.contains(extID), lostFunctionalityIfRemoved: "Disables \(name) when excluded.")
        }
    }

    private func updateSelectedOutcome(_ outcome: IntendedOutcome, for staged: StagedImportContext) {
        var updated = staged; updated.selectedOutcome = outcome; coordinator.activity.stageImport(updated)
    }

    private func commitOutcome(for staged: StagedImportContext, readiness: SigningReadinessReport?) {
        guard !isCommitting else { return }
        if staged.selectedOutcome == .signAndExport { runRealSignAndExport(for: staged); return }
        if staged.selectedOutcome == .installOnDevice, coordinator.activity.capacitySummary.remainingKnownSlots == 0 {
            coordinator.router.open(.fullCapacity(forJobID: activeJobID)); return
        }
        if let firstRoute = readiness?.blockers.first?.routeTarget {
            coordinator.router.open(firstRoute, preferInspector: horizontalSizeClass != .compact); return
        }
        runLocalPackageImport(for: staged, readiness: readiness)
    }

    private func runRealSignAndExport(for staged: StagedImportContext) {
        isCommitting = true; signedExportOutcome = nil; verificationResultNote = nil
        Task {
            defer { isCommitting = false }
            do {
                let outcome = try await coordinator.signAndExportStagedImport(
                    staged: staged, customization: staged.customization, customIconPNGData: customIconPNGData
                )
                activeJobID = outcome.jobID; signedExportOutcome = outcome
                exportDocument = VelaSignedIPADocument(fileURL: outcome.signedIPAURL)
                verificationResultNote = "Signed IPA verified and ready to export. Your original IPA remains untouched."
                isFileExporterPresented = true
            } catch {
                activeJobID = coordinator.activity.jobs.first(where: { $0.outcome == .signAndExport })?.id
                verificationResultNote = "Signing failed. Open Signing Identities to verify your certificate and provisioning profile, then try again."
            }
        }
    }

    private func runLocalPackageImport(for staged: StagedImportContext, readiness: SigningReadinessReport?) {
        let report = staged.packageReport
        let displayName = staged.customization.customDisplayName ?? report.displayName
        let bundleID = staged.customization.customBundleIdentifier ?? report.bundleIdentifier
        isCommitting = true
        let jobID = activeJobID ?? UUID(); activeJobID = jobID
        var job = JobRecord(
            id: jobID, bundleIdentifier: bundleID, appName: displayName, outcome: staged.selectedOutcome, stage: .preparing,
            teamID: coordinator.signingIdentities.first?.teamID, artifactDigest: report.sha256Digest,
            progress: .determinate(bytesCompleted: report.compressedFileBytes, totalBytes: report.compressedFileBytes),
            reservesDeviceSlot: staged.selectedOutcome == .installOnDevice
        )
        coordinator.activity.upsertJob(job)

        Task {
            defer { isCommitting = false }
            if staged.selectedOutcome == .installOnDevice {
                let res = await coordinator.capacityPlanner.reserveSlot(
                    for: jobID, appName: displayName, bundleIdentifier: bundleID,
                    teamID: coordinator.signingIdentities.first?.teamID ?? "", requiredNewAppIDs: max(0, readiness?.appIDCost ?? 1)
                )
                coordinator.activity.capacitySummary = await coordinator.capacityPlanner.currentSummary()
                switch res {
                case .blockedFull(_, _, _, let holders, let blockerJobID):
                    coordinator.activity.upsertJob(job.transitioning(to: .queued, waitReason: .waitingForSlot(holderName: holders.first ?? "Installed App", holderJobID: blockerJobID)))
                    coordinator.router.open(.fullCapacity(forJobID: jobID)); return
                case .blockedAppIDs(let needed, let available, _):
                    coordinator.activity.upsertJob(job.transitioning(to: .queued, waitReason: .waitingForAppIDs(needed: needed, available: available))); return
                case .reserved: break
                }
            }

            let archiveRelativePath = "Library/Archives/\(report.sha256Digest).ipa"
            let rootDir = coordinator.fileStore.rootDirectory; let customIcon = customIconPNGData
            let iconResult: (relativePath: String?, accentHex: String?)
            do {
                let sourceURL = staged.fileURL; let fileStore = coordinator.fileStore
                iconResult = try await Task.detached(priority: .userInitiated) {
                    let accessed = sourceURL.startAccessingSecurityScopedResource()
                    defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
                    try await fileStore.saveRawData(try Data(contentsOf: sourceURL, options: [.mappedIfSafe]), to: archiveRelativePath)
                    if let customIcon, !customIcon.isEmpty {
                        return AppIconCache.persistCustomIconPNG(customIcon, digest: VelaDigestHelper.sha256Hex(customIcon), rootDirectory: rootDir)
                    }
                    return AppIconCache.extractAndPersistIcon(from: sourceURL, sha256: report.sha256Digest, rootDirectory: rootDir)
                }.value
            } catch {
                let failure = VelaError(category: .archiveUnsafe, stage: "import_copy", userSummary: "Vela could not save a local copy of this package.", correctiveAction: "Verify free space and re-select the IPA from Files.", technicalCode: "IMPORT_ARCHIVE_COPY_FAILED", isRetryable: true)
                coordinator.activity.upsertJob(job.transitioning(to: .failed, error: failure))
                _ = await coordinator.capacityPlanner.releaseReservation(for: jobID)
                coordinator.activity.capacitySummary = await coordinator.capacityPlanner.currentSummary()
                verificationResultNote = "Vela could not save a local copy of this package. Your original IPA was not modified."
                coordinator.refreshLibraryBanner(); return
            }

            let record = AppRecord(
                bundleIdentifier: bundleID, displayName: displayName, copyKind: staged.selectedOutcome == .runInVela ? .guestInVela : .savedFile,
                version: AppVersionDescriptor(marketingVersion: report.marketingVersion, buildNumber: report.buildNumber, minimumOSVersion: report.minimumOSVersion, sizeBytes: report.compressedFileBytes, sha256Digest: report.sha256Digest),
                origin: AppOriginProvenance(kind: .filesImport), signingTeamID: coordinator.signingIdentities.first?.teamID,
                signingCertificateFingerprint: coordinator.signingIdentities.first?.fingerprintSHA256,
                archiveRelativePath: archiveRelativePath, iconRelativePath: iconResult.relativePath, iconAccentHex: iconResult.accentHex,
                embeddedExtensionBundleIDs: report.embeddedExtensionBundleIDs.filter { !staged.customization.removedExtensionBundleIDs.contains($0) },
                isFairPlayEncrypted: report.isFairPlayEncrypted
            )
            coordinator.library.upsert(record); job.appID = record.id

            if staged.selectedOutcome == .installOnDevice {
                let hasIdentity = !coordinator.signingIdentities.isEmpty
                coordinator.activity.upsertJob(job.transitioning(to: .queued, waitReason: hasIdentity ? .waitingForReconciliation : .waitingForKey))
                verificationResultNote = "Direct Home Screen installation requires a supported device-install route. Choose Sign & Export to produce a signed IPA now."
            } else {
                _ = await coordinator.guestContainers.ensureDefaultContainer(for: record.id)
                _ = await coordinator.guestVersions.registerVersion(GuestInstalledVersion(appID: record.id, marketingVersion: report.marketingVersion, buildNumber: report.buildNumber, binaryRelativePath: archiveRelativePath, sha256Digest: report.sha256Digest, isActiveVersion: true))
                coordinator.library.activeContainerNameByAppID[record.id] = GuestContainerStore.defaultInitialContainerName
                coordinator.activity.upsertJob(job.transitioning(to: .completed))
                verificationResultNote = "Package validated and saved to Vela with a Personal data container. Launch compatibility is verified separately when opened."
            }
            coordinator.refreshLibraryBanner()
        }
    }

    private func presentFileExporter() {
        guard let outcome = signedExportOutcome else { return }
        exportDocument = VelaSignedIPADocument(fileURL: outcome.signedIPAURL); isFileExporterPresented = true
    }
    private func cancelJob(_ job: JobRecord) {
        guard job.isCancellable else { return }
        coordinator.activity.upsertJob(job.transitioning(to: .cancelled))
        Task { _ = await coordinator.capacityPlanner.releaseReservation(for: job.id); coordinator.activity.capacitySummary = await coordinator.capacityPlanner.currentSummary() }
    }
    private func retryRecovery(for job: JobRecord) {
        if job.stage == .restoreIncomplete { coordinator.activity.upsertJob(job.transitioning(to: .restoringData)); return }
        coordinator.router.open(.job(jobID: job.id, accountScope: job.accountID))
    }
}
