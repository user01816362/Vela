import Foundation
import VelaCore
import VelaSigning

struct DiagnosticScenarioDraft: Sendable {
    let headline: String
    let explanation: String
    let actions: [HelpNavigationAction]
    let category: HelpDiagnosticCategory
    let confidence: VerificationConfidence
}

enum DiagnosticsScenarioEvaluators: Sendable {
    static func evaluate(
        input: HelpDiagnosticInput,
        appName: String,
        policy: RedactionPolicy
    ) -> DiagnosticScenarioDraft {
        if let job = input.job,
           job.stage == .restoreIncomplete || job.errorCategory == .restoreIncomplete {
            return DiagnosticScenarioDraft(
                headline: "\(appName) is installed, but data restore did not finish.",
                explanation: "Retry Restore resumes data recovery without reinstalling \(appName).",
                actions: [
                    HelpNavigationAction(
                        id: "open-restore-job",
                        title: "Review restore job",
                        target: .job(jobID: job.id, accountScope: job.accountID)
                    ),
                ],
                category: .restoreIncomplete,
                confidence: .verified
            )
        }

        if input.app?.isFairPlayEncrypted == true
            || input.job?.errorCategory == .fairPlayEncrypted
            || hasBlocker("fairplay_encryption", in: input.readinessReport) {
            let actions = input.app.map {
                [HelpNavigationAction(id: "open-app-detail", title: "View app details", target: .libraryApp(appID: $0.id))]
            } ?? []
            return DiagnosticScenarioDraft(
                headline: "\(appName) is protected by FairPlay encryption and cannot be re-signed or run in Vela.",
                explanation: "Install it through the App Store or TestFlight, or import an unencrypted build you own.",
                actions: actions,
                category: .fairPlayEncrypted,
                confidence: .verified
            )
        }

        if let draft = evaluateSlotReservation(input: input, appName: appName, policy: policy) {
            return draft
        }
        if let draft = evaluateAppIDQuota(input: input, appName: appName, policy: policy) {
            return draft
        }
        if hasBlocker("device_slots_full", in: input.readinessReport)
            || (input.capacity?.remainingKnownSlots == 0 && input.readinessReport?.outcome == .installOnDevice) {
            let maxSlots = input.capacity?.maxSlots ?? 3
            var explanation = "Run in Vela keeps your other apps installed when compatible, or you can manage device slots or sign and export instead."
            if input.capacity?.externalAppsState == .unverified {
                explanation += " Other apps installed outside Vela could not be verified."
            }
            return DiagnosticScenarioDraft(
                headline: "All \(maxSlots) device slots are in use, including Vela.",
                explanation: explanation,
                actions: [
                    HelpNavigationAction(
                        id: "manage-slots",
                        title: "Manage device slots",
                        target: .fullCapacity(forJobID: input.job?.id)
                    ),
                ],
                category: .slotsFull,
                confidence: input.capacity?.externalAppsState == .unverified ? .estimated : .verified
            )
        }
        if let draft = DiagnosticsSigningAndStoreEvaluators.evaluateGuest(input: input, appName: appName) {
            return draft
        }
        if let draft = DiagnosticsSigningAndStoreEvaluators.evaluateSigningBlockers(input: input) {
            return draft
        }
        if let store = input.store,
           let draft = DiagnosticsSigningAndStoreEvaluators.evaluateStore(store: store, appName: appName, app: input.app) {
            return draft
        }
        if input.developerMode == .disabled, let guidance = DeveloperModeStatus.disabled.guidanceMessage {
            return DiagnosticScenarioDraft(
                headline: "Developer Mode is turned off on this device.",
                explanation: guidance,
                actions: [
                    HelpNavigationAction(
                        id: "open-diagnostics-settings",
                        title: "Open Diagnostics",
                        target: .settings(section: "privacyAndDiagnostics")
                    ),
                ],
                category: .developerModeDisabled,
                confidence: .verified
            )
        }

        var actions: [HelpNavigationAction] = []
        if let app = input.app {
            actions.append(HelpNavigationAction(
                id: "open-app-detail",
                title: "Open \(appName)",
                target: .libraryApp(appID: app.id)
            ))
        } else if let job = input.job {
            actions.append(HelpNavigationAction(
                id: "open-job",
                title: "Open Activity",
                target: .job(jobID: job.id, accountScope: job.accountID)
            ))
        }
        let isReady = input.readinessReport?.readiness == .ready
        return DiagnosticScenarioDraft(
            headline: isReady
                ? "\(appName) passed current offline signing checks."
                : "No blocking signing error is recorded for \(appName).",
            explanation: "Offline diagnostics inspect verified app, queue, and signing evidence directly on this device without requiring AI or a cloud account.",
            actions: actions,
            category: isReady ? .ready : .general,
            confidence: input.readinessReport?.confidence ?? .unknown
        )
    }

    private static func evaluateSlotReservation(
        input: HelpDiagnosticInput,
        appName: String,
        policy: RedactionPolicy
    ) -> DiagnosticScenarioDraft? {
        if let job = input.job,
           case .waitingForSlot(let holderName, let holderJobID) = job.waitReason {
            let safeHolder = RedactionGuard.redactString(holderName, policy: policy)
            let queueTarget: VelaRouteTarget = holderJobID.map {
                .job(jobID: $0, accountScope: job.accountID)
            } ?? .fullCapacity(forJobID: job.id)
            return DiagnosticScenarioDraft(
                headline: "\(appName) needs a device slot. \(safeHolder) has reserved the last one.",
                explanation: "Removing \(safeHolder) from the queue keeps its downloaded file.",
                actions: [
                    HelpNavigationAction(id: "review-queue", title: "Review queue", target: queueTarget),
                    HelpNavigationAction(id: "manage-slots", title: "Manage slots", target: .fullCapacity(forJobID: job.id)),
                ],
                category: .slotReserved,
                confidence: .verified
            )
        }
        if let cap = input.capacity,
           cap.remainingKnownSlots == 0,
           let holder = cap.activeReservations.first(where: { $0.jobID != input.job?.id }) {
            let safeHolder = RedactionGuard.redactString(holder.appName, policy: policy)
            return DiagnosticScenarioDraft(
                headline: "\(appName) needs a device slot. \(safeHolder) has reserved the last one.",
                explanation: "Removing \(safeHolder) from the queue keeps its downloaded file.",
                actions: [
                    HelpNavigationAction(
                        id: "review-queue",
                        title: "Review queue",
                        target: .job(jobID: holder.jobID, accountScope: input.activeAccountID)
                    ),
                    HelpNavigationAction(
                        id: "manage-slots",
                        title: "Manage slots",
                        target: .fullCapacity(forJobID: input.job?.id)
                    ),
                ],
                category: .slotReserved,
                confidence: .verified
            )
        }
        return nil
    }

    private static func evaluateAppIDQuota(
        input: HelpDiagnosticInput,
        appName: String,
        policy: RedactionPolicy
    ) -> DiagnosticScenarioDraft? {
        var neededAndAvailable: (Int, Int)?
        if let job = input.job, case .waitingForAppIDs(let needed, let available) = job.waitReason {
            neededAndAvailable = (needed, available)
        } else if let report = input.readinessReport,
                  let cap = input.capacity,
                  report.appIDCost > cap.appIDQuota.availableCount {
            neededAndAvailable = (report.appIDCost, cap.appIDQuota.availableCount)
        } else if hasBlocker("app_id_quota_exhausted", in: input.readinessReport) {
            neededAndAvailable = (max(1, input.readinessReport?.appIDCost ?? 1), input.capacity?.appIDQuota.availableCount ?? 0)
        }
        guard let (needed, available) = neededAndAvailable else { return nil }

        let widgetOrExt = input.readinessReport?.extensionCosts.first(where: { $0.isIncluded && $0.requiresNewAppID })
        let headline: String
        if let ext = widgetOrExt, available == 0 {
            let safeExt = RedactionGuard.redactString(ext.displayName, policy: policy)
            headline = "\(appName)’s \(safeExt) needs a new App ID. Your team has none available."
        } else if available == 0 {
            headline = "\(appName) needs \(needed) new App ID\(needed == 1 ? "" : "s"). Your team has none available."
        } else {
            headline = "\(appName) needs \(needed) new App ID\(needed == 1 ? "" : "s"), and your team has \(available) available."
        }

        // Strict rule: NEVER fabricate an App ID reset date when none is explicitly recorded.
        let explanation: String
        if let verifiedRelease = input.capacity?.appIDQuota.nextExpectedReleaseDate {
            let formatted = ISO8601DateFormatter().string(from: verifiedRelease)
            explanation = "You can wait for an App ID to expire (next recorded expiry: \(formatted)) or review what changes without optional extensions."
        } else {
            explanation = "You can wait for an App ID to expire or review what changes without optional extensions. No exact reset date is available from the current team snapshot."
        }

        let target: VelaRouteTarget = input.app.map { .libraryApp(appID: $0.id) }
            ?? .fullCapacity(forJobID: input.job?.id)
        return DiagnosticScenarioDraft(
            headline: headline,
            explanation: explanation,
            actions: [HelpNavigationAction(id: "review-options", title: "Review options", target: target)],
            category: .appIDQuotaExhausted,
            confidence: .verified
        )
    }

    private static func hasBlocker(_ failedCheck: String, in report: SigningReadinessReport?) -> Bool {
        report?.blockers.contains { $0.failedCheck == failedCheck } ?? false
    }
}
