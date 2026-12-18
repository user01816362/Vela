import Foundation
import Testing
import VelaCore
import VelaSigning
@testable import VelaAssistant

@Suite("Deterministic Diagnostics · Offline Help & Stale Advice Invalidation")
struct DeterministicDiagnosticsTests {
    private let engine = DeterministicDiagnosticsEngine()
    private let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeReaderApp(isHidden: Bool = false, isFairPlay: Bool = false) -> AppRecord {
        AppRecord(
            bundleIdentifier: "com.example.reader",
            displayName: "Reader",
            copyKind: .savedFile,
            version: AppVersionDescriptor(marketingVersion: "2.1.0", buildNumber: "42"),
            origin: AppOriginProvenance(kind: .filesImport, acquiredAt: fixedDate),
            isHidden: isHidden,
            signingTeamID: "TEAM123456",
            isFairPlayEncrypted: isFairPlay
        )
    }

    private func makeReservedCapacity(holderJobID: UUID) -> CapacitySummarySnapshot {
        CapacitySummarySnapshot(
            activeInstalledCount: 2,
            hostCounted: true,
            reservedCount: 1,
            maxSlots: 3,
            remainingKnownSlots: 0,
            externalAppsState: .verified(0),
            appIDQuota: AppIDQuotaState(usedCount: 4, maxCount: 10),
            activeReservations: [
                SlotReservation(
                    jobID: holderJobID,
                    appName: "Sketch",
                    bundleIdentifier: "com.example.sketch",
                    teamID: "TEAM123456",
                    isSameIdentityUpdate: false,
                    slotCost: 1,
                    createdAt: fixedDate
                ),
            ],
            lastCheckedAt: fixedDate,
            capacityStatusLine: "2 active · 1 reserved by Sketch"
        )
    }

    @Test("Queued slot reservation explains Sketch conflict offline with typed navigation only")
    func queuedSlotReservationConflict() {
        let reader = makeReaderApp()
        let sketchJobID = UUID()
        let readerJob = JobRecord(
            appID: reader.id,
            bundleIdentifier: reader.bundleIdentifier,
            appName: reader.displayName,
            outcome: .installOnDevice,
            stage: .queued,
            waitReason: .waitingForSlot(holderName: "Sketch", holderJobID: sketchJobID),
            accountID: "acct-1",
            teamID: "TEAM123456"
        )
        let answer = engine.diagnose(HelpDiagnosticInput(
            question: "Why can't I install Reader?",
            app: reader,
            job: readerJob,
            capacity: makeReservedCapacity(holderJobID: sketchJobID),
            activeAccountID: "acct-1",
            activeTeamID: "TEAM123456",
            referenceDate: fixedDate
        ))

        #expect(answer.category == .slotReserved)
        #expect(answer.headline == "Reader needs a device slot. Sketch has reserved the last one.")
        #expect(answer.explanation == "Removing Sketch from the queue keeps its downloaded file.")
        #expect(answer.proposedActions.contains { $0.title == "Review queue" && $0.target == .job(jobID: sketchJobID, accountScope: "acct-1") })
        #expect(answer.proposedActions.allSatisfy { !$0.isDestructive })
        #expect(answer.evidenceBullets.contains { $0.contains("2 active · 1 reserved by Sketch") })
    }

    @Test("App ID exhaustion names widget extension and NEVER fabricates a reset date")
    func appIDExhaustionNeverFabricatesResetDate() {
        let reader = makeReaderApp()
        let report = SigningReadinessReport(
            outcome: .installOnDevice,
            readiness: .blocked,
            confidence: .verified,
            evidence: [],
            blockers: [
                SigningBlocker(
                    targetName: "Reader",
                    failedCheck: "app_id_quota_exhausted",
                    plainLanguageReason: "Reader needs 1 new App ID, and 0 are available.",
                    correctiveAction: "Review optional extensions.",
                    routeTarget: .fullCapacity(forJobID: nil)
                ),
            ],
            slotCost: 0,
            appIDCost: 1,
            extensionCosts: [
                ExtensionCostItem(
                    bundleIdentifier: "com.example.reader.widget",
                    displayName: "widget",
                    isOptional: true,
                    isIncluded: true,
                    requiresNewAppID: true,
                    lostCapabilityIfRemoved: "Home Screen widget stops updating"
                ),
            ],
            lastCheckedAt: fixedDate
        )
        let capacity = CapacitySummarySnapshot(
            activeInstalledCount: 2,
            hostCounted: true,
            reservedCount: 0,
            maxSlots: 3,
            remainingKnownSlots: 1,
            externalAppsState: .verified(0),
            appIDQuota: AppIDQuotaState(usedCount: 10, maxCount: 10, nextExpectedReleaseDate: nil),
            activeReservations: [],
            lastCheckedAt: fixedDate,
            capacityStatusLine: "2 of 3 active"
        )
        let answer = engine.diagnose(HelpDiagnosticInput(
            question: "Why can't I refresh Reader?",
            app: reader,
            readinessReport: report,
            capacity: capacity,
            activeTeamID: "TEAM123456",
            referenceDate: fixedDate
        ))

        #expect(answer.category == .appIDQuotaExhausted)
        #expect(answer.headline == "Reader’s widget needs a new App ID. Your team has none available.")
        #expect(answer.explanation.contains("No exact reset date is available"))
        #expect(!answer.explanation.contains("tomorrow"))
        #expect(answer.proposedActions.contains { $0.title == "Review options" })
    }

    @Test("Guest launch crash after passing signing test refuses to fabricate cause or suggest JIT cert")
    func guestLaunchCrashNeverFabricatesCause() {
        let reader = makeReaderApp()
        let guest = GuestHelpSnapshot(
            appID: reader.id,
            appName: "Reader",
            bundleIdentifier: reader.bundleIdentifier,
            testLibraryPassed: true,
            launchStatus: .crashLoopDetected,
            activeContainerName: "Personal",
            hasStaleContainerLink: false,
            credentialGroupIsolated: true,
            consecutiveCrashCount: 3,
            lastLaunchAttemptAt: fixedDate
        )
        let answer = engine.diagnose(HelpDiagnosticInput(app: reader, guest: guest, referenceDate: fixedDate))

        #expect(answer.category == .guestLaunchCrash)
        #expect(answer.headline == "The signing test passed. Reader stopped during launch. The cause is still unknown.")
        #expect(answer.confidence == .unknown)
        #expect(!answer.explanation.localizedCaseInsensitiveContains("buy a JIT certificate"))
        #expect(answer.explanation.contains("paused automatic relaunch"))
    }

    @Test("Context fingerprint detects stale advice immediately when queue, reservation, account, or team changes")
    func staleAdviceInvalidationOnContextMutation() {
        let reader = makeReaderApp()
        let baseCapacity = makeReservedCapacity(holderJobID: UUID())
        let input1 = HelpDiagnosticInput(
            app: reader,
            capacity: baseCapacity,
            activeAccountID: "acct-A",
            activeTeamID: "TEAM111111",
            referenceDate: fixedDate
        )
        let answer1 = engine.diagnose(input1)
        #expect(!answer1.isOutdated(comparedTo: engine.computeContextFingerprint(for: input1)))

        // Asking a different question on unchanged state stays fresh.
        let differentQuestion = HelpDiagnosticInput(
            question: "How do slots work?",
            app: reader,
            capacity: baseCapacity,
            activeAccountID: "acct-A",
            activeTeamID: "TEAM111111",
            referenceDate: fixedDate.addingTimeInterval(10)
        )
        #expect(!answer1.isOutdated(comparedTo: engine.computeContextFingerprint(for: differentQuestion)))

        // Removing reservation, changing account, or changing team invalidates old advice.
        let freedCapacity = CapacitySummarySnapshot(
            activeInstalledCount: 2,
            hostCounted: true,
            reservedCount: 0,
            maxSlots: 3,
            remainingKnownSlots: 1,
            externalAppsState: .verified(0),
            appIDQuota: AppIDQuotaState(usedCount: 5, maxCount: 10),
            activeReservations: [],
            lastCheckedAt: fixedDate,
            capacityStatusLine: "2 of 3 active"
        )
        let fpAfterCancel = engine.computeContextFingerprint(for: HelpDiagnosticInput(
            app: reader, capacity: freedCapacity, activeAccountID: "acct-A", activeTeamID: "TEAM111111", referenceDate: fixedDate
        ))
        let fpAfterAccount = engine.computeContextFingerprint(for: HelpDiagnosticInput(
            app: reader, capacity: baseCapacity, activeAccountID: "acct-B", activeTeamID: "TEAM111111", referenceDate: fixedDate
        ))
        let fpAfterTeam = engine.computeContextFingerprint(for: HelpDiagnosticInput(
            app: reader, capacity: baseCapacity, activeAccountID: "acct-A", activeTeamID: "TEAM222222", referenceDate: fixedDate
        ))
        #expect(answer1.isOutdated(comparedTo: fpAfterCancel))
        #expect(answer1.stalenessNotice(comparedTo: fpAfterCancel) != nil)
        #expect(answer1.isOutdated(comparedTo: fpAfterAccount))
        #expect(answer1.isOutdated(comparedTo: fpAfterTeam))
    }

    @Test("Restore incomplete recommends Retry Restore, respects P7 Developer Mode, and redacts hidden apps")
    func restoreIncompleteDeveloperModeAndHiddenAppRedaction() {
        let secretApp = makeReaderApp(isHidden: true)
        let restoreJob = JobRecord(
            appID: secretApp.id,
            bundleIdentifier: secretApp.bundleIdentifier,
            appName: secretApp.displayName,
            outcome: .installOnDevice,
            stage: .restoreIncomplete,
            accountID: "acct-1",
            errorSummary: "Failed restoring /Users/alice/Documents/Reader for alice@example.com",
            errorCategory: .restoreIncomplete,
            canRetryRestoreOnly: true
        )
        let answer = engine.diagnose(HelpDiagnosticInput(
            app: secretApp,
            job: restoreJob,
            developerMode: .unknown,
            referenceDate: fixedDate
        ))

        #expect(answer.category == .restoreIncomplete)
        #expect(answer.explanation.contains("Retry Restore"))
        #expect(answer.explanation.contains("without reinstalling"))
        #expect(!answer.headline.contains("Reader"))
        #expect(!answer.explanation.contains("Reader"))
        #expect(answer.evidenceBullets.allSatisfy { !$0.contains("alice@example.com") && !$0.contains("/Users/alice") })
        #expect(!answer.explanation.contains("Turn on Developer Mode"))

        let devDisabledAnswer = engine.diagnose(HelpDiagnosticInput(developerMode: .disabled, referenceDate: fixedDate))
        #expect(devDisabledAnswer.category == .developerModeDisabled)
        #expect(devDisabledAnswer.explanation.contains("Developer Mode"))
    }

    @Test("Offline certificate trust, host entitlement blockers, and Store handoff remain honest")
    func offlineTrustEntitlementAndStoreDiagnostics() {
        let offlineReport = SigningReadinessReport(
            outcome: .signAndExport,
            readiness: .actionRequired,
            confidence: .unknown,
            evidence: [],
            blockers: [
                SigningBlocker(
                    targetName: "Signing Identity",
                    failedCheck: "trust_check_offline",
                    plainLanguageReason: "Certificate status couldn't be checked.",
                    correctiveAction: "Retry check when online.",
                    isHardBlocker: false
                ),
            ],
            slotCost: 0,
            appIDCost: 0,
            extensionCosts: [],
            lastCheckedAt: fixedDate
        )
        let offlineAnswer = engine.diagnose(HelpDiagnosticInput(readinessReport: offlineReport, referenceDate: fixedDate))
        #expect(offlineAnswer.category == .trustOffline)
        #expect(offlineAnswer.explanation.contains("not been marked revoked"))

        let entReport = SigningReadinessReport(
            outcome: .runInVela,
            readiness: .blocked,
            confidence: .verified,
            evidence: [],
            blockers: [
                SigningBlocker(
                    targetName: "VelaLiveProcess",
                    failedCheck: "extension_get_task_allow",
                    plainLanguageReason: "VelaLiveProcess is missing the development entitlement required to run guests.",
                    correctiveAction: "Reinstall Vela with a development profile."
                ),
            ],
            slotCost: 0,
            appIDCost: 0,
            extensionCosts: [],
            lastCheckedAt: fixedDate
        )
        let entAnswer = engine.diagnose(HelpDiagnosticInput(readinessReport: entReport, referenceDate: fixedDate))
        #expect(entAnswer.category == .entitlementMismatch)
        #expect(entAnswer.explanation.contains("VelaLiveProcess"))
        #expect(entAnswer.explanation.contains("Re-importing a signing key cannot change an installed entitlement"))

        let store = StoreHelpSnapshot(
            sourceID: "appstore",
            sourceDomain: "apps.apple.com",
            bundleIdentifier: "com.example.reader",
            appName: "Reader",
            retrievalState: .appStoreHandoffOnly
        )
        let storeAnswer = engine.diagnose(HelpDiagnosticInput(store: store, referenceDate: fixedDate))
        #expect(storeAnswer.category == .storeRetrieval)
        #expect(storeAnswer.explanation.contains("Open in App Store"))
    }
}
