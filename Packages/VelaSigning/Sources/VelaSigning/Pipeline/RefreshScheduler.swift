import Foundation
import VelaCore

/// Schedules app renewals by earliest effective expiry, keeps Vela self-refresh strictly LAST
/// as a separately journaled step, verifies per-target profiles explicitly, and preserves
/// verified successes when retrying only failed items.
public struct RefreshScheduler: Sendable {
    public static let hostSelfRefreshNotice = "Vela may close. Reopen to check renewal."

    public init() {}

    public func buildPlan(candidates: [RefreshCandidate]) -> RefreshBatchPlan {
        var eligibleNonHost: [RefreshPlanEntry] = []
        var skipped: [RefreshPlanEntry] = []
        var hostEntry: RefreshPlanEntry?

        for candidate in candidates {
            let app = candidate.appRecord
            if !candidate.isManagedByVela {
                skipped.append(RefreshPlanEntry(
                    appID: app.id,
                    bundleIdentifier: app.bundleIdentifier,
                    displayName: app.displayName,
                    isHostApp: app.isHostApp,
                    effectiveExpiryDate: candidate.effectiveExpiryDate,
                    certificateExpiry: candidate.certificateExpiry,
                    profileExpiry: candidate.profileExpiry,
                    initialState: .skippedForeign,
                    skipReason: "Installed outside Vela; not eligible for automatic refresh."
                ))
                continue
            }

            if !app.isHostApp && candidate.runningState == .confirmedRunning {
                skipped.append(RefreshPlanEntry(
                    appID: app.id,
                    bundleIdentifier: app.bundleIdentifier,
                    displayName: app.displayName,
                    isHostApp: false,
                    effectiveExpiryDate: candidate.effectiveExpiryDate,
                    certificateExpiry: candidate.certificateExpiry,
                    profileExpiry: candidate.profileExpiry,
                    initialState: .skippedRunning,
                    skipReason: "\(app.displayName) is currently open."
                ))
                continue
            }

            if app.isHostApp {
                if candidate.hasVerifiedSelfRefreshRoute {
                    hostEntry = RefreshPlanEntry(
                        appID: app.id,
                        bundleIdentifier: app.bundleIdentifier,
                        displayName: app.displayName,
                        isHostApp: true,
                        effectiveExpiryDate: candidate.effectiveExpiryDate,
                        certificateExpiry: candidate.certificateExpiry,
                        profileExpiry: candidate.profileExpiry,
                        initialState: .queued,
                        skipReason: nil,
                        selfRefreshNotice: Self.hostSelfRefreshNotice
                    )
                } else {
                    skipped.append(RefreshPlanEntry(
                        appID: app.id,
                        bundleIdentifier: app.bundleIdentifier,
                        displayName: app.displayName,
                        isHostApp: true,
                        effectiveExpiryDate: candidate.effectiveExpiryDate,
                        certificateExpiry: candidate.certificateExpiry,
                        profileExpiry: candidate.profileExpiry,
                        initialState: .unconfirmed,
                        skipReason: "Self-refresh requires a verified route on this device."
                    ))
                }
                continue
            }

            eligibleNonHost.append(RefreshPlanEntry(
                appID: app.id,
                bundleIdentifier: app.bundleIdentifier,
                displayName: app.displayName,
                isHostApp: false,
                effectiveExpiryDate: candidate.effectiveExpiryDate,
                certificateExpiry: candidate.certificateExpiry,
                profileExpiry: candidate.profileExpiry,
                initialState: .queued
            ))
        }

        eligibleNonHost.sort { lhs, rhs in
            switch (lhs.effectiveExpiryDate, rhs.effectiveExpiryDate) {
            case (.some(let lDate), .some(let rDate)):
                if lDate != rDate { return lDate < rDate }
                return lhs.displayName < rhs.displayName
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return lhs.displayName < rhs.displayName
            }
        }

        var executionQueue = eligibleNonHost
        if let hostEntry {
            executionQueue.append(hostEntry)
        }

        return RefreshBatchPlan(
            eligibleApps: eligibleNonHost,
            skippedApps: skipped,
            hostSelfRefreshEntry: hostEntry,
            orderedExecutionQueue: executionQueue
        )
    }

    /// Explicitly matches every main & extension bundle ID to its authorized provisioning profile.
    /// Never assumes the first profile in a dictionary or array belongs to the main target.
    public func mapTargetProfiles(
        mainBundleID: String,
        extensionBundleIDs: [String],
        providedProfiles: [ProvisioningProfileInfo]
    ) throws -> [String: ProvisioningProfileInfo] {
        let allTargets = [mainBundleID] + extensionBundleIDs
        var mapped: [String: ProvisioningProfileInfo] = [:]

        for target in allTargets {
            let exact = providedProfiles.first { profile in
                guard let appID = profile.entitlements.applicationIdentifier,
                      let split = EntitlementSemantics.splitApplicationIdentifier(appID) else {
                    return false
                }
                return split.bundleIdentifier == target
            }
            let wildcard = providedProfiles.first { $0.authorizesBundleIdentifier(target) }
            guard let chosen = exact ?? wildcard else {
                throw VelaError.credentialMissing(
                    stage: "refresh_profile_mapping",
                    summary: "No provisioning profile matched target '\(target)'.",
                    action: "Provide valid provisioning profiles for the main app and every embedded extension.",
                    code: "REFRESH_MISSING_TARGET_PROFILE"
                )
            }
            mapped[target] = chosen
        }
        return mapped
    }

    /// Reconciles actual renewal outcome after OS handoff or Vela relaunch.
    /// A queued or sent receipt NEVER becomes `.verified` without confirmed device expiry improvement.
    public func reconcileOutcome(
        priorExpiry: Date?,
        observedExpiry: Date?,
        wasSent: Bool,
        deviceConfirmed: Bool
    ) -> RefreshItemState {
        guard wasSent else { return .queued }
        guard deviceConfirmed else { return .unconfirmed }
        guard let observedExpiry else { return .unconfirmed }
        if let priorExpiry {
            return observedExpiry > priorExpiry ? .verified : .unconfirmed
        }
        return .verified
    }

    public func buildBatchResult(
        batchID: UUID = UUID(),
        results: [RefreshItemResult],
        attemptedAt: Date = Date(),
        persistedReceiptBeforeHostClose: Bool = false
    ) -> RefreshBatchResult {
        let verifiedCount = results.filter { $0.state == .verified }.count
        let openCount = results.filter { $0.state == .skippedRunning }.count
        let attentionCount = results.filter { $0.state == .failed || $0.state == .unconfirmed }.count

        var parts: [String] = []
        if verifiedCount > 0 { parts.append("\(verifiedCount) renewed") }
        if openCount > 0 { parts.append("\(openCount) open") }
        if attentionCount > 0 { parts.append("\(attentionCount) needs attention") }
        let summary = parts.isEmpty ? "No apps needed refresh" : parts.joined(separator: " · ")

        let lastVerified = verifiedCount > 0 ? attemptedAt : nil
        return RefreshBatchResult(
            batchID: batchID,
            results: results,
            lastAttemptedAt: attemptedAt,
            lastVerifiedRenewalAt: lastVerified,
            summaryLine: summary,
            persistedReceiptBeforeHostClose: persistedReceiptBeforeHostClose
        )
    }

    /// Returns ONLY failed or unconfirmed items to retry, leaving all verified successes untouched.
    public func retryFailedOnly(from batch: RefreshBatchResult) -> [RefreshItemResult] {
        batch.results.filter { $0.state == .failed || $0.state == .unconfirmed }
    }

    /// Groups managed apps expiring simultaneously into a single reminder window.
    public func nextExpiryReminderGroup(
        candidates: [RefreshCandidate],
        leadTimeSeconds: TimeInterval = 24 * 3600,
        groupingToleranceSeconds: TimeInterval = 3600,
        now: Date = Date()
    ) -> ExpiryReminderGroup? {
        let managedWithExpiry = candidates
            .filter { $0.isManagedByVela }
            .compactMap { candidate -> (RefreshCandidate, Date)? in
                guard let expiry = candidate.effectiveExpiryDate else { return nil }
                return (candidate, expiry)
            }
            .sorted { $0.1 < $1.1 }

        guard let earliest = managedWithExpiry.first else { return nil }
        let windowEnd = earliest.1.addingTimeInterval(max(0, groupingToleranceSeconds))
        let grouped = managedWithExpiry.filter { $0.1 <= windowEnd }
        let triggerDate = max(now, earliest.1.addingTimeInterval(-max(0, leadTimeSeconds)))

        return ExpiryReminderGroup(
            triggerDate: triggerDate,
            earliestExpiryDate: earliest.1,
            affectedAppNames: grouped.map { $0.0.appRecord.displayName }.sorted(),
            affectedAppIDs: grouped.map { $0.0.appRecord.id }
        )
    }
}
