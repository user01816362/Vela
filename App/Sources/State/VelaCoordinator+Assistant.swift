import Foundation
import VelaAssistant
import VelaCore
import VelaGuests
import VelaSigning
import VelaStore

/// Identifies the live app, job, and optional question scope for contextual Help diagnostics.
public struct HelpContext: Sendable, Equatable, Hashable {
    public let appID: UUID?
    public let jobID: UUID?
    public let question: String?

    public init(appID: UUID? = nil, jobID: UUID? = nil, question: String? = nil) {
        self.appID = appID
        self.jobID = jobID
        self.question = question
    }
}

public extension VelaAppCoordinator {
    /// Creates a host-only Keychain API key store backed by the coordinator's scoped `KeychainVault`.
    func makeCloudAPIKeyStore() -> CloudAPIKeyStore {
        CloudAPIKeyStore(vault: keychainVault)
    }

    /// Registers all verified opt-in cloud presets with `providerRouter`, refreshes
    /// `help.availableProviders`, and returns cloud provider IDs that have a saved Keychain key.
    func syncAssistantProviders(using keyStore: CloudAPIKeyStore) async -> Set<String> {
        for preset in AssistantProviderDescriptor.verifiedCloudPresets {
            await providerRouter.registerProvider(preset)
        }
        help.availableProviders = await providerRouter.availableProviders()
        return await configuredCloudProviderIDs(using: keyStore)
    }

    /// Returns verified cloud preset IDs with a live, non-empty API key in host-only Keychain.
    func configuredCloudProviderIDs(using keyStore: CloudAPIKeyStore) async -> Set<String> {
        let indexed = (try? await keyStore.configuredProviderIDs()) ?? []
        var verified: Set<String> = []
        for preset in AssistantProviderDescriptor.verifiedCloudPresets where indexed.contains(preset.id) {
            if let key = try? await keyStore.loadAPIKey(forProviderID: preset.id), !key.isEmpty {
                verified.insert(preset.id)
            }
        }
        return verified
    }

    /// Returns verified opt-in cloud providers that currently have a saved API key in Keychain.
    func configuredCloudProviders(using keyStore: CloudAPIKeyStore) async -> [AssistantProviderDescriptor] {
        let configuredIDs = await configuredCloudProviderIDs(using: keyStore)
        return AssistantProviderDescriptor.verifiedCloudPresets.filter { configuredIDs.contains($0.id) }
    }

    /// Builds a `RedactionPolicy` scrubbing hidden apps and every stored cloud API key.
    func redactionPolicy(using keyStore: CloudAPIKeyStore) async -> RedactionPolicy {
        let secretTokens = await keyStore.allSecretsForRedaction()
        return RedactionPolicy.fromApps(library.records, customSecretTokens: secretTokens)
    }

    /// Evaluates live signing readiness from staged imports or current host/extension snapshots,
    /// saved signing identities, capacity summary, and embedded extensions.
    func evaluateCurrentSigningReadiness(for app: AppRecord?, job: JobRecord?) -> SigningReadinessReport {
        let targetBundleID = app?.bundleIdentifier ?? job?.bundleIdentifier
        if let targetBundleID,
           let staged = activity.stagedImports.values.first(where: { $0.packageReport.bundleIdentifier == targetBundleID }),
           let existing = staged.readinessByOutcome[job?.outcome ?? staged.selectedOutcome] {
            return existing
        }

        let outcome = resolvedDiagnosticOutcome(for: app, job: job)
        let matchingIdentity = app?.signingCertificateFingerprint.flatMap { fp in
            signingIdentities.first { $0.fingerprintSHA256 == fp }
        } ?? signingIdentities.first

        let extensionCosts = (app?.embeddedExtensionBundleIDs ?? []).map { extID in
            ExtensionCostItem(
                bundleIdentifier: extID,
                displayName: extID.split(separator: ".").last.map(String.init) ?? extID,
                isOptional: true,
                isIncluded: true,
                requiresNewAppID: true,
                existingMapping: nil,
                lostCapabilityIfRemoved: "Disables this app extension if removed before signing."
            )
        }

        let needsNewSlot = outcome == .installOnDevice && (app?.copyKind != .installedOnDevice || job != nil)
        let bundleID = targetBundleID ?? hostEntitlementAudit?.bundleIdentifier ?? Bundle.main.bundleIdentifier ?? "app.vela.ios"
        let context = SigningAssessmentContext(
            appName: app?.displayName ?? job?.appName ?? "Vela",
            targetBundleID: bundleID,
            isFairPlayEncrypted: app?.isFairPlayEncrypted ?? (job?.errorCategory == .fairPlayEncrypted),
            hostSnapshot: hostLayerSnapshot,
            extensionSnapshot: extensionLayerSnapshot,
            importedIdentity: matchingIdentity,
            knownHostTeamID: hostEntitlementAudit?.teamID ?? signingIdentities.first?.teamID,
            slotCost: needsNewSlot ? 1 : 0,
            remainingKnownSlots: activity.capacitySummary.remainingKnownSlots,
            availableAppIDs: activity.capacitySummary.appIDQuota.availableCount,
            extensionCosts: extensionCosts,
            appIDCost: needsNewSlot ? (1 + extensionCosts.count) : 0
        )
        return decisionEngine.assess(outcome: outcome, context: context)
    }

    /// Builds a live `HelpDiagnosticInput` with real signing readiness, capacity, guest container/crash
    /// status, store feed/version suppression state, and redaction policy.
    func makeLiveHelpDiagnosticInput(
        for context: HelpContext,
        redactionPolicy: RedactionPolicy? = nil
    ) async -> HelpDiagnosticInput {
        let explicitJob = context.jobID.flatMap { activity.job(id: $0) }
        let app = (context.appID ?? explicitJob?.appID).flatMap { library.record(id: $0) }
        let job = explicitJob ?? app.flatMap { activity.activeJob(forAppID: $0.id) }
        let readiness = evaluateCurrentSigningReadiness(for: app, job: job)
        let guestSnapshot = await buildLiveGuestHelpSnapshot(for: app, job: job)
        let storeSnapshot = await buildLiveStoreHelpSnapshot(for: app, job: job)

        return HelpDiagnosticInput(
            question: context.question,
            app: app,
            job: job,
            readinessReport: readiness,
            capacity: activity.capacitySummary,
            guest: guestSnapshot,
            store: storeSnapshot,
            activeAccountID: store.activePurchasingAccountID,
            activeTeamID: signingIdentities.first?.teamID ?? hostEntitlementAudit?.teamID,
            developerMode: .unknown,
            redactionPolicy: redactionPolicy ?? RedactionPolicy.fromApps(library.records)
        )
    }

    /// Summarizes verified live coordinator signals as portable facts for `TaskEvidenceJournal`.
    func liveDiagnosticContextFacts(for context: HelpContext) -> [VerifiedFact] {
        var facts: [VerifiedFact] = [
            VerifiedFact(
                id: "live-library-summary",
                category: "library",
                statement: "Library tracks \(library.records.count) app record(s), \(library.occupiedDeviceSlotCount) installed on device, and \(library.updateAvailableAppIDs.count) pending update(s).",
                evidenceSource: "LibraryStore"
            ),
        ]
        if let banner = library.consequentialBanner {
            let detail = banner.detail.map { " (\($0))" } ?? ""
            facts.append(VerifiedFact(
                id: "live-library-banner", category: "library_banner",
                statement: "Active Library alert: \(banner.kind.rawValue)\(detail).",
                evidenceSource: "LibraryStore"
            ))
        }
        if let hostAudit = hostEntitlementAudit {
            let gta = hostAudit.getTaskAllow.map { $0 ? "enabled" : "absent" } ?? "unknown"
            let appGroup = hostAudit.appGroupPathAccessible.map { $0 ? "accessible" : "inaccessible" } ?? "unknown"
            facts.append(VerifiedFact(
                id: "live-host-audit", category: "entitlements",
                statement: "Host entitlements: get-task-allow=\(gta), appGroup=\(appGroup), profile=\(hostAudit.provisioningKind.rawValue).",
                evidenceSource: "TargetEntitlementAuditor"
            ))
        }
        if let extAudit = extensionEntitlementAudit {
            facts.append(VerifiedFact(
                id: "live-ext-audit", category: "entitlements",
                statement: "VelaLiveProcess extension is \(extAudit.extensionPresent ? "present" : "missing"); host-only Keychain isolated=\(!extAudit.hasHostOnlyKeychainGroup).",
                evidenceSource: "TargetEntitlementAuditor"
            ))
        }
        if let batch = lastRefreshBatchResult {
            facts.append(VerifiedFact(
                id: "live-refresh-batch", category: "refresh",
                statement: "Last refresh batch: \(batch.summaryLine).",
                evidenceSource: "RefreshScheduler"
            ))
        }
        if let storeBatch = store.lastBatchRefreshResult {
            facts.append(VerifiedFact(
                id: "live-store-refresh", category: "store",
                statement: "Last source refresh: \(storeBatch.summaryText).",
                evidenceSource: "SourceCatalogEngine"
            ))
        }
        if let health = systemHealthSnapshot, health.isCrashLoopDetected {
            facts.append(VerifiedFact(
                id: "live-health-crash-loop", category: "health",
                statement: "System health recorded \(health.recentAbortCount) recent unexpected exit(s); guest auto-relaunch remains paused.",
                evidenceSource: "SystemHealthGuard"
            ))
        }
        if let appID = context.appID, let activeName = library.activeContainerNameByAppID[appID] {
            facts.append(VerifiedFact(
                id: "live-guest-container", category: "guest",
                statement: "Active guest data container selected: \(activeName).",
                evidenceSource: "GuestContainerStore"
            ))
        }
        return facts
    }

    private func resolvedDiagnosticOutcome(for app: AppRecord?, job: JobRecord?) -> IntendedOutcome {
        if let job { return job.outcome }
        guard let app else { return .installOnDevice }
        switch app.copyKind {
        case .guestInVela: return .runInVela
        case .savedFile, .signedOutput: return .signAndExport
        case .installedOnDevice, .inactiveBackup: return .installOnDevice
        }
    }

    private func buildLiveGuestHelpSnapshot(for app: AppRecord?, job: JobRecord?) async -> GuestHelpSnapshot? {
        let hasContainers = app.map { !(library.containersByAppID[$0.id]?.isEmpty ?? true) } ?? false
        guard app?.copyKind == .guestInVela || job?.outcome == .runInVela || hasContainers else { return nil }

        let targetAppID = app?.id ?? job?.appID
        let activeContainer: GuestContainer?
        if let targetAppID {
            var resolved = await guestContainers.activeSelection(for: targetAppID)
            if resolved == nil, let activeID = app?.activeGuestContainerID {
                resolved = await guestContainers.container(id: activeID)
            }
            activeContainer = resolved
                ?? library.containersByAppID[targetAppID]?.first(where: \.isDefault)
                ?? library.containersByAppID[targetAppID]?.first
        } else {
            activeContainer = nil
        }

        let containerID = activeContainer?.id ?? app?.activeGuestContainerID
        var hasStaleLink = false
        if let containerID {
            if case .ready = await guestContainers.resolveForLaunch(containerID: containerID) {
                hasStaleLink = false
            } else {
                hasStaleLink = true
            }
        }

        var crashCount = 0
        var lastLaunchAt: Date?
        var isCrashLoopGuarded = false
        if let targetAppID, let containerID {
            let crash = await guestLauncher.crashTracker.state(for: targetAppID, containerID: containerID)
            crashCount = crash.consecutiveFailureCount
            lastLaunchAt = crash.lastSuccessfulLaunchAt
            isCrashLoopGuarded = crash.isCrashLoopGuarded
        }

        let launchStatus: GuestLaunchStatus = if isCrashLoopGuarded { .crashLoopDetected }
            else if crashCount > 0 { .crashedOnLaunch }
            else if hasStaleLink { .staleContainerLink }
            else if job?.errorCategory == .guestIsolationBlocked { .blockedByIsolation }
            else if lastLaunchAt != nil { .launchVerified }
            else { .notAttempted }

        let credentialIsolated: Bool? = activeContainer?.credentialGroupID != nil
            ? true
            : (job?.errorCategory == .guestIsolationBlocked ? false : nil)

        return GuestHelpSnapshot(
            appID: targetAppID,
            appName: app?.displayName ?? job?.appName ?? "Guest App",
            bundleIdentifier: app?.bundleIdentifier ?? job?.bundleIdentifier ?? "",
            testLibraryPassed: nil,
            launchStatus: launchStatus,
            activeContainerName: activeContainer?.name ?? targetAppID.flatMap { library.activeContainerNameByAppID[$0] },
            hasStaleContainerLink: hasStaleLink,
            credentialGroupIsolated: credentialIsolated,
            consecutiveCrashCount: crashCount,
            lastLaunchAttemptAt: lastLaunchAt
        )
    }

    private func buildLiveStoreHelpSnapshot(for app: AppRecord?, job: JobRecord?) async -> StoreHelpSnapshot? {
        if let app {
            let feed = app.origin.sourceID.flatMap { store.feedsBySourceID[$0] }
                ?? store.feedsBySourceID.values.first { $0.apps.contains { $0.bundleIdentifier == app.bundleIdentifier } }
            let sourceID = app.origin.sourceID ?? feed?.id
            let sourceDomain = app.origin.sourceDomain ?? feed?.domain

            var skippedVersion: String?
            if let sourceID {
                let scope = VersionScopeKey(
                    bundleIdentifier: app.bundleIdentifier,
                    sourceID: sourceID,
                    releaseChannel: app.version.releaseChannel
                )
                switch await versionDecisions.activeRules(for: scope).first {
                case .pauseThrough(let version): skippedVersion = version.canonicalKey
                case .skipBuild(let build): skippedVersion = build.canonicalKey
                case nil: break
                }
            }

            let sourceFailed = sourceID.map { id in
                store.lastBatchRefreshResult?.failedSources.contains { $0.sourceID == id } ?? false
            } ?? false

            let retrievalState: StoreRetrievalState
            if app.origin.kind == .appStoreCatalog { retrievalState = .appStoreHandoffOnly }
            else if app.origin.kind == .testFlightCatalog { retrievalState = .testFlightHandoffOnly }
            else if app.origin.digestMatchesFeed == false { retrievalState = .digestMismatch }
            else if let originAccount = app.origin.accountID,
                    let activeAccount = store.activePurchasingAccountID,
                    originAccount != activeAccount { retrievalState = .accountMismatch }
            else if skippedVersion != nil { retrievalState = .pausedOrSkippedVersion }
            else if sourceFailed || store.pendingDomainChange != nil { retrievalState = .sourceStale }
            else if feed != nil || sourceID != nil { retrievalState = .available }
            else { return nil }

            return StoreHelpSnapshot(
                sourceID: sourceID,
                sourceDomain: sourceDomain,
                bundleIdentifier: app.bundleIdentifier,
                appName: app.displayName,
                storefrontRegion: store.browsingRegionCode,
                purchasingAccountID: app.origin.accountID ?? store.activePurchasingAccountID,
                retrievalState: retrievalState,
                skippedOrPausedVersion: skippedVersion,
                lastRefreshedAt: feed?.lastSuccessfulRefreshAt
            )
        }

        guard let failed = store.lastBatchRefreshResult?.failedSources.first else { return nil }
        let feed = store.feedsBySourceID[failed.sourceID]
        return StoreHelpSnapshot(
            sourceID: failed.sourceID,
            sourceDomain: feed?.domain,
            bundleIdentifier: job?.bundleIdentifier ?? failed.sourceID,
            appName: failed.sourceName,
            storefrontRegion: store.browsingRegionCode,
            purchasingAccountID: store.activePurchasingAccountID,
            retrievalState: .sourceStale,
            lastRefreshedAt: feed?.lastSuccessfulRefreshAt
        )
    }
}
