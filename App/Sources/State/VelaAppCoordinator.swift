import Foundation
import Observation
import VelaAssistant
import VelaCore
import VelaDesignSystem
import VelaGuests
import VelaSigning
import VelaStore

/// Thin composition root coordinating Vela's isolated stores and pure-Swift domain engines.
@MainActor
@Observable
public final class VelaAppCoordinator {
    public let router = VelaRouter()
    public let library: LibraryStore
    public let store = StoreBrowseState()
    public let activity = ActivityQueueState()
    public let help = HelpSessionState()

    public var appearanceMode: VelaAppearanceMode = .system {
        didSet { persistAppearanceMode() }
    }
    public var pendingImportedFileURL: URL?
    public var hostEntitlementAudit: TargetEntitlementAudit?
    public var extensionEntitlementAudit: TargetEntitlementAudit?
    public var hostLayerSnapshot: TargetLayerSnapshot?
    public var extensionLayerSnapshot: TargetLayerSnapshot?
    public var signingIdentities: [SigningIdentityRecord] = []
    public var lastRefreshBatchResult: RefreshBatchResult?
    public var backupSnapshots: [BackupManifest] = []
    public var unlinkedDataCandidates: [UnlinkedDataCandidate] = []
    public var systemHealthSnapshot: SystemHealthSnapshot?
    public var lastSupportReport: RedactedSupportReport?

    // Domain engines (actors / Sendable value types)
    public let fileStore: AtomicFileStore
    public let keychainVault: KeychainVault
    public let healthGuard: SystemHealthGuard
    public let decisionEngine = SigningDecisionEngine()
    public let identityStore: PKCS12IdentityStore
    public let capacityPlanner: CapacityPlanner
    public let swapPlanner = ManagedSwapPlanner()
    public let refreshScheduler = RefreshScheduler()
    public let backupEngine = EncryptedBackupEngine()
    public let storeAccounts = StoreAccountManager()
    public let catalogEngine: SourceCatalogEngine
    public let transferQueue: TransferQueueEngine
    public let versionDecisions: VersionDecisionStore
    public let guestContainers: GuestContainerStore
    public let credentialAllocator: CredentialGroupAllocator
    public let guestLauncher: GuestLaunchCoordinator
    public let guestVersions: GuestVersionManager
    public let cacheCleanup = CacheCleanupPlanner()
    public let hiddenPrivacy = HiddenAppPrivacyGuard()
    public let diagnosticsEngine = DeterministicDiagnosticsEngine()
    public let providerRouter = ModelProviderRouter()

    private let appearanceKey = "vela.appearance.mode"

    public init(rootDirectory: URL? = nil) {
        let baseURL = rootDirectory ?? Self.defaultDataDirectory()
        let atomicStore = AtomicFileStore(rootDirectory: baseURL)
        let keychainScope = VelaBundleAuditHelper.resolveKeychainIdentityScope()
        let vault = KeychainVault(
            processRole: .hostApp,
            appIdentifierPrefix: keychainScope.prefix,
            baseBundleIdentifier: keychainScope.baseBundleID
        )

        self.fileStore = atomicStore
        self.keychainVault = vault
        self.healthGuard = SystemHealthGuard(store: atomicStore)
        self.library = LibraryStore(fileStore: atomicStore)
        self.identityStore = PKCS12IdentityStore(
            vault: vault,
            accessGroup: vault.resolvedAccessGroup(for: .hostOnly)
        )
        self.capacityPlanner = CapacityPlanner(store: atomicStore)
        self.catalogEngine = SourceCatalogEngine(
            fetcher: URLSessionSourceFeedFetcher(),
            fileStore: atomicStore
        )
        self.transferQueue = TransferQueueEngine(
            rootDirectory: baseURL.appendingPathComponent("Transfers", isDirectory: true)
        )
        self.versionDecisions = VersionDecisionStore(fileStore: atomicStore)
        self.guestContainers = GuestContainerStore(fileStore: atomicStore)
        self.credentialAllocator = CredentialGroupAllocator(
            capacity: 32,
            clearanceVerifier: KeychainVaultClearanceVerifier(
                vault: vault,
                appIdentifierPrefix: keychainScope.prefix,
                baseBundleIdentifier: keychainScope.baseBundleID
            )
        )
        self.guestLauncher = GuestLaunchCoordinator(containerStore: self.guestContainers)
        self.guestVersions = GuestVersionManager(fileStore: atomicStore)

        if let raw = UserDefaults.standard.string(forKey: appearanceKey),
           let saved = VelaAppearanceMode(rawValue: raw) {
            self.appearanceMode = saved
        }
    }

    public func bootstrap() async {
        await library.loadPersisted()
        await versionDecisions.loadPersisted()
        await guestContainers.loadPersisted()
        await guestVersions.loadPersisted()
        await healthGuard.loadPersistedSentinel()
        _ = await healthGuard.recordSessionStart()
        await healthGuard.startCollectingMetricDiagnostics()
        try? await identityStore.loadPersistedIndex()
        await capacityPlanner.loadPersistedReservations()
        _ = try? await transferQueue.restoreJournal()

        let auditResult = await Task.detached(priority: .utility) {
            VelaBundleAuditHelper.performLiveSelfAudit()
        }.value
        hostLayerSnapshot = auditResult.hostSnapshot
        extensionLayerSnapshot = auditResult.extensionSnapshot
        hostEntitlementAudit = auditResult.hostAudit
        extensionEntitlementAudit = auditResult.extensionAudit

        await syncPersistedGuestContainersIntoLibrary()
        await syncCatalogStateIntoStore()

        signingIdentities = await identityStore.listIdentities()
        backupSnapshots = await backupEngine.listSnapshots()
        activity.capacitySummary = await capacityPlanner.currentSummary()
        activity.transfers = await transferQueue.allTransfers()
        store.accounts = await storeAccounts.allAccounts()
        store.activePurchasingAccountID = await storeAccounts.activePurchasingAccount()?.id
        store.browsingRegionCode = await storeAccounts.contextBinding().browsingRegionCode
        store.updateAvailableScopes(hasUpdates: !library.updateAvailableAppIDs.isEmpty)
        await providerRouter.setActiveAccount(store.activePurchasingAccountID)
        help.availableProviders = await providerRouter.availableProviders()

        VelaIntentStore.shared.updateRecords(library.records)
        VelaIntentStore.shared.setRefreshHandler { [weak self] targetAppID in
            guard let self else { return nil }
            return await self.queueRefreshBatchFromIntent(targetAppID: targetAppID)
        }

        systemHealthSnapshot = await healthGuard.captureSnapshot(for: fileStore.rootDirectory)
        refreshLibraryBanner()
    }

    public func refreshLibraryBanner() {
        library.updateConsequentialBanner(
            activeJobs: activity.activeJobs,
            signingReadinessByAppID: [:]
        )
    }

    public func importLocalIPA(from url: URL) async {
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                return try ArchiveSafetyValidator.validate(fileURL: url)
            }.value
            let extensionItems = report.embeddedExtensionBundleIDs.map { extID in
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
            let context = SigningAssessmentContext(
                appName: report.displayName,
                targetBundleID: report.bundleIdentifier,
                isFairPlayEncrypted: report.isFairPlayEncrypted,
                hostSnapshot: hostLayerSnapshot,
                extensionSnapshot: extensionLayerSnapshot,
                importedIdentity: signingIdentities.first,
                remainingKnownSlots: activity.capacitySummary.remainingKnownSlots,
                availableAppIDs: activity.capacitySummary.appIDQuota.availableCount,
                extensionCosts: extensionItems,
                appIDCost: 1 + extensionItems.count
            )
            let installReport = decisionEngine.assess(outcome: .installOnDevice, context: context)
            let guestReport = decisionEngine.assess(outcome: .runInVela, context: context)
            let exportReport = decisionEngine.assess(outcome: .signAndExport, context: context)
            let recommended: IntendedOutcome = if installReport.readiness == .ready {
                .installOnDevice
            } else if guestReport.readiness == .ready {
                .runInVela
            } else {
                .signAndExport
            }
            let staged = StagedImportContext(
                fileURL: url,
                packageReport: report,
                readinessByOutcome: [
                    .installOnDevice: installReport,
                    .runInVela: guestReport,
                    .signAndExport: exportReport,
                ],
                recommendedOutcome: recommended
            )
            activity.stageImport(staged)
            router.open(.importReview(stagingID: staged.id))
        } catch let error as VelaError {
            activity.lastError = error
        } catch {
            activity.lastError = VelaError(
                category: .archiveUnsafe,
                stage: "import",
                userSummary: "Vela could not read this package.",
                correctiveAction: "Verify the file is a valid IPA archive and try again.",
                technicalCode: error.localizedDescription,
                isRetryable: true
            )
        }
    }

    public func openContextualHelp(
        appID: UUID? = nil,
        jobID: UUID? = nil,
        preferInspector: Bool = false
    ) {
        let app = appID.flatMap { library.record(id: $0) }
        let job = jobID.flatMap { activity.job(id: $0) }
        let input = HelpDiagnosticInput(
            app: app,
            job: job,
            readinessReport: nil,
            capacity: activity.capacitySummary,
            activeAccountID: store.activePurchasingAccountID,
            activeTeamID: signingIdentities.first?.teamID,
            developerMode: .unknown,
            redactionPolicy: RedactionPolicy.fromApps(library.records)
        )
        let answer = diagnosticsEngine.diagnose(input)
        help.anchorAppID = appID
        help.anchorAppName = app?.displayName ?? job?.appName
        help.anchorJobID = jobID
        help.isContextChipAttached = (app != nil || job != nil)
        help.deterministicAnswer = answer
        help.currentContextFingerprint = answer.contextFingerprint
        router.presentHelp(anchorAppID: appID, anchorJobID: jobID, preferInspector: preferInspector)
    }

    public func buildSupportReport(for jobID: UUID?) {
        let job = jobID.flatMap { activity.job(id: $0) }
        let input = SupportReportInput(
            stage: job?.stage.rawValue ?? "general",
            route: job?.outcome.rawValue ?? "library",
            osBuild: ProcessInfo.processInfo.operatingSystemVersionString,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
            eventDate: job?.updatedAt ?? Date(),
            errorCategory: job?.errorCategory ?? activity.lastError?.category ?? .unknown,
            developerMode: .unknown,
            technicalCode: activity.lastError?.technicalCode ?? job?.stage.rawValue ?? "none",
            rawDiagnosticNotes: job?.errorSummary ?? activity.lastError?.userSummary
        )
        lastSupportReport = SupportReportBuilder.build(from: input, for: .supportExport)
        router.activeSheet = .supportReport(jobID: jobID)
    }

    private func queueRefreshBatchFromIntent(targetAppID: UUID?) async -> RefreshBatchResult {
        let visibleInstalled = library.records.filter { record in
            !record.isHidden && record.copyKind == .installedOnDevice
                && (targetAppID == nil || record.id == targetAppID)
        }
        let candidates = visibleInstalled.map { record in
            RefreshCandidate(
                appRecord: record,
                certificateExpiry: record.isHostApp ? hostEntitlementAudit?.certificateExpiry : nil,
                profileExpiry: record.effectiveExpiryDate,
                isManagedByVela: true,
                runningState: .notRunning,
                hasVerifiedSelfRefreshRoute: false
            )
        }
        let plan = refreshScheduler.buildPlan(candidates: candidates)
        let now = Date()
        let results = plan.orderedExecutionQueue.map { entry in
            RefreshItemResult(
                appID: entry.appID,
                bundleIdentifier: entry.bundleIdentifier,
                displayName: entry.displayName,
                isHostApp: entry.isHostApp,
                state: .queued,
                priorExpiryDate: entry.effectiveExpiryDate,
                observedExpiryDate: nil,
                attemptedAt: now
            )
        }
        let batch = refreshScheduler.buildBatchResult(
            results: results,
            attemptedAt: now,
            persistedReceiptBeforeHostClose: plan.orderedExecutionQueue.contains(where: \.isHostApp)
        )
        lastRefreshBatchResult = batch
        refreshLibraryBanner()
        return batch
    }

    private func syncPersistedGuestContainersIntoLibrary() async {
        let all = await guestContainers.allContainers()
        let grouped = Dictionary(grouping: all, by: \.appID)
        library.containersByAppID = grouped
        for (appID, containers) in grouped {
            let active = await guestContainers.activeSelection(for: appID)
                ?? containers.first(where: \.isDefault)
                ?? containers.first
            if let active {
                library.activeContainerNameByAppID[appID] = active.name
            }
        }
    }

    public func persistCatalogIndex() async {
        await VelaCatalogPersistenceHelper.save(from: catalogEngine, to: fileStore)
    }

    private func syncCatalogStateIntoStore() async {
        let restored = await VelaCatalogPersistenceHelper.restore(into: catalogEngine, from: fileStore)
        store.registeredSources = restored.sources
        store.sourceFolders = restored.folders
        store.feedsBySourceID = restored.feeds
    }

    private func persistAppearanceMode() {
        UserDefaults.standard.set(appearanceMode.rawValue, forKey: appearanceKey)
    }

    private static func defaultDataDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("Vela", isDirectory: true)
    }
}
