import CryptoKit
import Foundation
import VelaCore
import VelaSigning

/// 100% offline deterministic diagnostics engine shared with contextual help sheets.
/// Produces plain-language explanations, redacted evidence bullets, typed navigation
/// actions (never direct state mutation), and a SHA-256 `contextFingerprint` to detect stale advice.
public struct DeterministicDiagnosticsEngine: Sendable {
    public init() {}

    public func diagnose(_ input: HelpDiagnosticInput) -> DeterministicHelpAnswer {
        let policy = effectivePolicy(for: input)
        let fingerprint = computeContextFingerprint(for: input)
        let rawName = input.app?.displayName
            ?? input.job?.appName
            ?? input.guest?.appName
            ?? input.store?.appName
            ?? "This app"
        let appName = RedactionGuard.redactString(rawName, policy: policy)

        let draft = DiagnosticsScenarioEvaluators.evaluate(
            input: input,
            appName: appName,
            policy: policy
        )
        let evidence = buildRedactedEvidence(for: input, policy: policy)

        return DeterministicHelpAnswer(
            headline: RedactionGuard.redactString(draft.headline, policy: policy),
            explanation: RedactionGuard.redactString(draft.explanation, policy: policy),
            evidenceBullets: evidence,
            proposedActions: draft.actions,
            contextFingerprint: fingerprint,
            category: draft.category,
            confidence: draft.confidence,
            generatedAt: input.referenceDate
        )
    }

    public func computeContextFingerprint(for input: HelpDiagnosticInput) -> String {
        var parts: [String] = [
            "acct:\(input.activeAccountID ?? "-")",
            "team:\(input.activeTeamID ?? "-")",
            "dev:\(input.developerMode.rawValue)",
        ]

        if let app = input.app {
            let expiry = app.effectiveExpiryDate.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
            parts.append(
                "app:\(app.id.uuidString)|\(app.bundleIdentifier)|\(app.copyKind.rawValue)|\(app.signingTeamID ?? "-")|\(expiry)|h:\(app.isHidden)|fp:\(app.isFairPlayEncrypted)"
            )
        }
        if let job = input.job {
            parts.append(
                "job:\(job.id.uuidString)|\(job.stage.rawValue)|\(describeWaitReason(job.waitReason))|\(job.accountID ?? "-")|\(job.teamID ?? "-")|res:\(job.reservesDeviceSlot)|err:\(job.errorCategory?.rawValue ?? "-")"
            )
        }
        if let report = input.readinessReport {
            let blockerSig = report.blockers
                .map { "\($0.targetName):\($0.failedCheck):\($0.isHardBlocker)" }
                .sorted()
                .joined(separator: ",")
            let extSig = report.extensionCosts
                .map { "\($0.bundleIdentifier):\($0.isIncluded):\($0.requiresNewAppID)" }
                .sorted()
                .joined(separator: ",")
            parts.append(
                "readiness:\(report.outcome.rawValue)|\(report.readiness.rawValue)|s:\(report.slotCost)|id:\(report.appIDCost)|b:[\(blockerSig)]|e:[\(extSig)]"
            )
        }
        if let cap = input.capacity {
            let resSig = cap.activeReservations
                .sorted { $0.jobID.uuidString < $1.jobID.uuidString }
                .map { "\($0.jobID.uuidString):\($0.bundleIdentifier):\($0.slotCost)" }
                .joined(separator: ",")
            let releaseStamp = cap.appIDQuota.nextExpectedReleaseDate
                .map { String(Int($0.timeIntervalSince1970)) } ?? "-"
            parts.append(
                "cap:\(cap.activeInstalledCount)/\(cap.maxSlots)|r:\(cap.reservedCount)|rem:\(cap.remainingKnownSlots)|q:\(cap.appIDQuota.usedCount)/\(cap.appIDQuota.maxCount)|rel:\(releaseStamp)|res:[\(resSig)]"
            )
        }
        if let guest = input.guest {
            parts.append(
                "guest:\(guest.bundleIdentifier)|\(guest.launchStatus.rawValue)|tl:\(guest.testLibraryPassed.map(String.init) ?? "-")|stale:\(guest.hasStaleContainerLink)|iso:\(guest.credentialGroupIsolated.map(String.init) ?? "-")|c:\(guest.consecutiveCrashCount)"
            )
        }
        if let store = input.store {
            parts.append(
                "store:\(store.sourceID ?? "-")|\(store.bundleIdentifier)|\(store.purchasingAccountID ?? "-")|\(store.retrievalState.rawValue)|skip:\(store.skippedOrPausedVersion ?? "-")"
            )
        }

        let canonical = parts.joined(separator: "\n")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func buildRedactedEvidence(
        for input: HelpDiagnosticInput,
        policy: RedactionPolicy
    ) -> [String] {
        var bullets: [String] = []
        if let cap = input.capacity {
            bullets.append("Device capacity: \(cap.capacityStatusLine)")
            bullets.append("App IDs: \(cap.appIDQuota.usedCount) of \(cap.appIDQuota.maxCount) used (\(cap.appIDQuota.availableCount) available)")
            if !cap.activeReservations.isEmpty {
                let holders = cap.activeReservations.map(\.appName).joined(separator: ", ")
                bullets.append("Queued slot reservations: \(holders)")
            }
        }
        if let job = input.job {
            bullets.append("Job stage: \(job.stage.rawValue) (\(job.outcome.rawValue))")
            if let summary = job.errorSummary, !summary.isEmpty {
                bullets.append("Recorded job error: \(summary)")
            }
        }
        if let report = input.readinessReport {
            bullets.append("Readiness (\(report.outcome.rawValue)): \(report.readiness.rawValue) [\(report.confidence.rawValue)]")
            for item in report.evidence.prefix(4) {
                bullets.append("\(item.targetName) · \(item.key) [\(item.status.rawValue)]: \(item.detail)")
            }
        }
        if let guest = input.guest {
            bullets.append("Guest status: \(guest.launchStatus.rawValue)")
            if let testPassed = guest.testLibraryPassed {
                bullets.append("Signing test library: \(testPassed ? "passed" : "failed")")
            }
        }
        if let store = input.store, let domain = store.sourceDomain {
            bullets.append("Source domain: \(domain) (\(store.retrievalState.rawValue))")
        }
        return RedactionGuard.redactLines(bullets, policy: policy)
    }

    private func effectivePolicy(for input: HelpDiagnosticInput) -> RedactionPolicy {
        guard let app = input.app, app.isHidden else {
            return input.redactionPolicy
        }
        return input.redactionPolicy.merging(hiddenApps: [
            HiddenAppRedactionEntry(displayName: app.displayName, bundleIdentifier: app.bundleIdentifier),
        ])
    }

    private func describeWaitReason(_ reason: JobWaitReason) -> String {
        switch reason {
        case .queuePosition(let pos): return "pos:\(pos)"
        case .waitingForSlot(let holder, let id): return "slot:\(holder):\(id?.uuidString ?? "-")"
        case .waitingForAppIDs(let needed, let avail): return "appid:\(needed)/\(avail)"
        case .waitingForNetwork: return "network"
        case .waitingForKey: return "key"
        case .waitingForReconciliation: return "reconcile"
        case .none: return "none"
        }
    }
}
