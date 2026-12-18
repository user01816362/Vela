import SwiftUI
import VelaCore
import VelaDesignSystem
import VelaGuests
import VelaSigning
import VelaStore

struct DetailActionFeedback: Equatable {
    enum Message: Equatable {
        case localized(LocalizedStringResource)
        case verbatim(String)
    }

    let message: Message
    let tone: VelaStatusTone
}

struct DetailActionFeedbackBanner: View {
    let feedback: DetailActionFeedback
    let onDismiss: @MainActor () -> Void

    var body: some View {
        switch feedback.message {
        case .localized(let resource):
            VelaStatusBanner(
                resource,
                tone: feedback.tone,
                actionTitle: "Dismiss",
                action: onDismiss
            )
        case .verbatim(let text):
            VelaStatusBanner(
                verbatim: text,
                tone: feedback.tone,
                actionTitle: "Dismiss",
                action: onDismiss
            )
        }
    }
}

extension AppDetailScreen {
    func assessLibraryRecord(_ record: AppRecord) -> SigningReadinessReport {
        let outcome: IntendedOutcome = switch record.copyKind {
        case .guestInVela: .runInVela
        case .installedOnDevice, .inactiveBackup: .installOnDevice
        case .savedFile, .signedOutput: .signAndExport
        }
        let context = SigningAssessmentContext(
            appName: record.displayName,
            targetBundleID: record.bundleIdentifier,
            isFairPlayEncrypted: record.isFairPlayEncrypted,
            hostSnapshot: coordinator.hostLayerSnapshot,
            extensionSnapshot: coordinator.extensionLayerSnapshot,
            importedIdentity: coordinator.signingIdentities.first,
            remainingKnownSlots: coordinator.activity.capacitySummary.remainingKnownSlots,
            availableAppIDs: coordinator.activity.capacitySummary.appIDQuota.availableCount,
            appIDCost: 1 + record.embeddedExtensionBundleIDs.count
        )
        return coordinator.decisionEngine.assess(outcome: outcome, context: context)
    }

    func findStoreListing(for record: AppRecord) -> SourceAppListing? {
        if let sourceID = record.origin.sourceID,
           let pair = coordinator.store.listing(sourceID: sourceID, bundleIdentifier: record.bundleIdentifier) {
            return pair.1
        }
        return coordinator.store.feedsBySourceID.values
            .flatMap(\.apps)
            .first { $0.bundleIdentifier == record.bundleIdentifier }
    }

    func resolveStoreRoute(
        listing: SourceAppListing,
        version: SourceVersionEntry?
    ) -> AcquisitionRouteDecision {
        guard let url = version?.downloadURL else {
            return .blocked(
                error: VelaError.networkBlocked(
                    stage: "store_detail",
                    summary: "No compatible download link was provided by this source.",
                    code: "STORE_NO_DOWNLOAD_URL"
                ),
                evidenceStatus: .blocked
            )
        }
        let candidate = AcquisitionCandidate(
            bundleIdentifier: listing.bundleIdentifier,
            displayName: listing.name,
            version: AppVersionDescriptor(
                marketingVersion: version?.version ?? "1.0",
                buildNumber: version?.buildVersion,
                minimumOSVersion: version?.minOSVersion,
                sizeBytes: version?.size,
                sha256Digest: version?.sha256,
                releaseChannel: version?.channel ?? "stable"
            ),
            sourceKind: .altSourceHTTPS(
                downloadURL: url,
                expectedSHA256: version?.sha256,
                sourceDomain: listing.sourceDomain
            )
        )
        return AcquisitionRouteResolver.resolve(candidate)
    }

    func handleLibraryPrimaryAction(record: AppRecord, job: JobRecord?) {
        if let job, !job.stage.isTerminal {
            if job.stage == .checkingInstallation {
                coordinator.router.open(.job(jobID: job.id, accountScope: job.accountID))
            } else {
                cancelJob(job)
            }
            return
        }
        if let job, job.stage == .restoreIncomplete {
            retryRestoreOnly(job)
            return
        }
        switch record.copyKind {
        case .installedOnDevice:
            coordinator.router.open(.settings(section: SettingsSectionKind.refreshSchedule.rawValue))
        case .guestInVela:
            launchGuestApp(record)
        case .savedFile, .signedOutput, .inactiveBackup:
            coordinator.router.activeSheet = .reviewOptions(appID: record.id)
        }
    }

    func launchGuestApp(_ record: AppRecord) {
        Task {
            let activeContainer: GuestContainer
            if let selected = await coordinator.guestContainers.activeSelection(for: record.id) {
                activeContainer = selected
            } else {
                activeContainer = await coordinator.guestContainers.ensureDefaultContainer(
                    for: record.id,
                    isHiddenApp: record.isHidden
                )
            }
            let hostAudit = coordinator.hostEntitlementAudit
            let extAudit = coordinator.extensionEntitlementAudit
            let hostValid = hostAudit?.getTaskAllow == true
            let extValid = extAudit?.extensionPresent == true
                && extAudit?.getTaskAllow == true
                && extAudit?.hasHostOnlyKeychainGroup == false
                && !(extAudit?.sharedAppGroupsIntersection.isEmpty ?? true)
            let blockingReason: String? = (hostValid && extValid)
                ? nil
                : "Installed Vela host or VelaLiveProcess entitlements have not been verified for guest execution on this device."
            let readiness = HostRuntimeReadiness(
                hostEntitlementsValid: hostValid,
                extensionEntitlementsValid: extValid,
                signingTestLibraryPassed: false,
                guestProcessIsolationProven: false,
                blockingReason: blockingReason
            )
            let fixture = GuestFixtureDescriptor(
                appID: record.id,
                bundleIdentifier: record.bundleIdentifier,
                appName: record.displayName,
                versionDisplay: record.version.formattedDisplayVersion,
                isTrustedOwnedFixture: false,
                isHidden: record.isHidden
            )
            let outcome = await coordinator.guestLauncher.beginLaunch(
                fixture: fixture,
                containerID: activeContainer.id,
                sceneIdentifier: "primary",
                readiness: readiness
            )
            setActionFeedback(feedbackForGuestOutcome(outcome))
        }
    }

    private func feedbackForGuestOutcome(_ outcome: GuestLaunchOutcome) -> DetailActionFeedback {
        switch outcome {
        case .launched(let lease, _):
            return DetailActionFeedback(
                message: .localized("Launch session prepared for \(lease.containerName). Observed guest execution is verified separately."),
                tone: .positive
            )
        case .reusedExistingWindow(let lease, _):
            return DetailActionFeedback(
                message: .localized("Reusing active session for \(lease.containerName)."),
                tone: .neutral
            )
        case .deduplicatedInFlight:
            return DetailActionFeedback(
                message: .localized("A launch is already opening for this data container."),
                tone: .neutral
            )
        case .blockedByTrustBoundary(_, let reason), .blockedByEntitlements(let reason, _):
            return DetailActionFeedback(message: .verbatim(reason), tone: .attention)
        case .blockedByMissingData(let containerName, _, _):
            return DetailActionFeedback(
                message: .localized("Data container \(containerName) is unavailable. Reconnect its folder or choose another data container."),
                tone: .critical
            )
        case .blockedByBusySession(let activeContainerName, _, _):
            return DetailActionFeedback(
                message: .localized("\(activeContainerName) is already open in this scene. Close the active session first."),
                tone: .attention
            )
        case .blockedByCrashLoop:
            return DetailActionFeedback(
                message: .localized("Safe recovery is active after repeated launch failures. Review recovery options below."),
                tone: .critical
            )
        case .crashedAtStage(let stage, _, _, _):
            let isolatedStage = "\u{2066}\(stage)\u{2069}"
            return DetailActionFeedback(
                message: .localized("Launch stopped at \(isolatedStage). Your data container was not modified."),
                tone: .critical
            )
        }
    }

    func handleStoreRouteAction(
        route: AcquisitionRouteDecision,
        listing: SourceAppListing,
        version: SourceVersionEntry?,
        openExternalURL: @escaping @MainActor (URL) -> Void,
        preferInspector: Bool
    ) {
        switch route {
        case .directAuthorizedDownload(let url, let digest, _, _):
            Task {
                do {
                    let transfer = try await coordinator.transferQueue.enqueueTransfer(
                        bundleIdentifier: listing.bundleIdentifier,
                        appName: listing.name,
                        outcome: .installOnDevice,
                        sourceURL: url,
                        suggestedFilename: "\(listing.name).ipa",
                        expectedTotalBytes: version?.size,
                        expectedSHA256: digest,
                        accountID: coordinator.store.activePurchasingAccountID,
                        sourceID: listing.sourceID
                    )
                    coordinator.activity.transfers = await coordinator.transferQueue.allTransfers()
                    coordinator.activity.upsertJob(transfer.job)
                    coordinator.router.open(.job(jobID: transfer.job.id, accountScope: transfer.job.accountID))
                } catch let error as VelaError {
                    coordinator.activity.lastError = error
                    setActionFeedback(DetailActionFeedback(message: .verbatim(error.userSummary), tone: .critical))
                } catch {
                    let wrapped = VelaError(
                        category: .networkBlocked,
                        stage: "store_download",
                        userSummary: "Vela could not queue this download.",
                        correctiveAction: "Verify the source link and try again.",
                        technicalCode: error.localizedDescription,
                        isRetryable: true
                    )
                    coordinator.activity.lastError = wrapped
                    setActionFeedback(DetailActionFeedback(message: .verbatim(error.localizedDescription), tone: .critical))
                }
            }
        case .handoffToAppStore(let url, _, _, _), .handoffToTestFlight(let url, _, _, _):
            openExternalURL(url)
        case .blocked:
            coordinator.openContextualHelp(appID: nil, jobID: nil, preferInspector: preferInspector)
        }
    }

    func cancelJob(_ job: JobRecord) {
        guard job.isCancellable else { return }
        coordinator.activity.upsertJob(job.transitioning(to: .cancelled))
        Task {
            _ = await coordinator.capacityPlanner.releaseReservation(for: job.id)
            coordinator.activity.capacitySummary = await coordinator.capacityPlanner.currentSummary()
        }
    }

    func retryRestoreOnly(_ job: JobRecord) {
        guard job.stage == .restoreIncomplete else { return }
        coordinator.activity.upsertJob(job.transitioning(to: .restoringData))
        coordinator.refreshLibraryBanner()
    }
}
