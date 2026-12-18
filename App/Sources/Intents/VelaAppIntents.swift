import AppIntents
import Foundation
import os
import VelaCore
import VelaSigning

/// Localized App Intent errors surfaced directly to Siri and Shortcuts.
public enum VelaIntentError: Error, CustomLocalizedStringResourceConvertible, Sendable {
    case noManagedApps
    case cancelledByUser
    case timedOut
    case appUnavailable

    public var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noManagedApps:
            "There are no managed device apps ready to refresh in Vela."
        case .cancelledByUser:
            "App refresh was cancelled before finishing."
        case .timedOut:
            "App refresh ran out of background time. Open Vela to review remaining renewals."
        case .appUnavailable:
            "The selected app is no longer available in Vela."
        }
    }
}

/// Long-running, cancellable iOS 27 App Intent that refreshes expiring managed apps
/// in expiry order while keeping Vela self-refresh strictly last and excluding hidden apps.
public struct RefreshAppsIntent: AppIntent, LongRunningIntent, CancellableIntent {
    public static let title: LocalizedStringResource = "Refresh Expiring Apps"
    public static let description = IntentDescription(
        LocalizedStringResource(
            "Renews managed apps in expiry order and keeps Vela self-refresh as the final step.",
            comment: "Shortcuts description for Refresh Expiring Apps intent."
        )
    )
    public static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(
        title: LocalizedStringResource("App", comment: "Optional app parameter for Refresh Expiring Apps intent.")
    )
    public var targetApp: VelaAppEntity?

    @Dependency private var store: VelaIntentStore

    public static var parameterSummary: some ParameterSummary {
        When(\.$targetApp, .hasAnyValue) {
            Summary("Refresh \(\.$targetApp)")
        } otherwise: {
            Summary("Refresh expiring apps")
        }
    }

    public init() {}

    public init(targetApp: VelaAppEntity?) {
        self.targetApp = targetApp
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let cancelState = OSAllocatedUnfairLock(initialState: RefreshCancellationState())
        progress.localizedDescription = String(
            localized: "Refreshing apps in Vela",
            comment: "Live Activity progress title for RefreshAppsIntent."
        )

        let summaryDialog: LocalizedStringResource = try await performBackgroundTask(options: []) {
            let workTask = Task<LocalizedStringResource, Error> {
                try await executeRefreshWork(cancelState: cancelState)
            }

            let preCancelledReason: IntentCancellationReason? = cancelState.withLock { state in
                state.activeTask = workTask
                if let reason = state.reason {
                    workTask.cancel()
                    return reason
                }
                return nil
            }
            if let preCancelledReason {
                throw preCancelledReason == .timeout ? VelaIntentError.timedOut : VelaIntentError.cancelledByUser
            }
            defer {
                cancelState.withLock { $0.activeTask = nil }
            }

            do {
                return try await workTask.value
            } catch is CancellationError {
                let reason = cancelState.withLock { $0.reason }
                throw reason == .timeout ? VelaIntentError.timedOut : VelaIntentError.cancelledByUser
            }
        } onCancel: { reason in
            cancelState.withLock { state in
                state.reason = reason
                state.activeTask?.cancel()
            }
        }

        if let reason = cancelState.withLock({ $0.reason }) {
            throw reason == .timeout ? VelaIntentError.timedOut : VelaIntentError.cancelledByUser
        }

        return .result(dialog: IntentDialog(summaryDialog))
    }

    private func executeRefreshWork(
        cancelState: OSAllocatedUnfairLock<RefreshCancellationState>
    ) async throws -> LocalizedStringResource {
        let visibleInstalled = store.expiringInstalledRecords()
        let scopedRecords: [AppRecord]
        if let targetApp {
            guard let match = visibleInstalled.first(where: { $0.id == targetApp.id }) else {
                throw VelaIntentError.appUnavailable
            }
            scopedRecords = [match]
        } else {
            scopedRecords = visibleInstalled
        }

        guard !scopedRecords.isEmpty else {
            throw VelaIntentError.noManagedApps
        }

        let scheduler = RefreshScheduler()
        let candidates = scopedRecords.map { record in
            RefreshCandidate(
                appRecord: record,
                profileExpiry: record.effectiveExpiryDate,
                isManagedByVela: true,
                runningState: .notRunning,
                hasVerifiedSelfRefreshRoute: false
            )
        }
        let plan = scheduler.buildPlan(candidates: candidates)
        let queue = plan.orderedExecutionQueue
        progress.totalUnitCount = Int64(max(queue.count, 1))
        progress.completedUnitCount = 0

        try checkCancelled(cancelState)

        if let batchResult = try await store.invokeRefreshHandler(targetAppID: targetApp?.id) {
            try checkCancelled(cancelState)
            let verifiedCount = batchResult.results.filter { $0.state == .verified }.count
            let queuedCount = batchResult.results.filter { $0.state == .queued || $0.state == .sent }.count
            let attentionCount = batchResult.results.filter { $0.state == .failed || $0.state == .unconfirmed }.count
            progress.completedUnitCount = progress.totalUnitCount

            if verifiedCount > 0 && attentionCount > 0 {
                return "Refreshed \(verifiedCount) apps. \(attentionCount) need attention in Vela."
            }
            if verifiedCount > 0 {
                return "Refreshed \(verifiedCount) apps in Vela."
            }
            if queuedCount > 0 {
                return "Prepared refresh queue for \(queuedCount) apps in Vela. Open Vela to confirm renewal on device."
            }
            if attentionCount > 0 {
                return "\(attentionCount) apps need attention in Vela before renewing."
            }
            return "No apps were eligible for automatic background refresh. Open Vela to review."
        }

        for (index, entry) in queue.enumerated() {
            try checkCancelled(cancelState)
            progress.localizedAdditionalDescription = entry.displayName
            progress.completedUnitCount = Int64(index + 1)
        }

        if queue.isEmpty {
            if systemContext.currentMode.canContinueInForeground {
                try await continueInForeground(
                    "Open Vela to review skipped or unconfirmed renewals?",
                    alwaysConfirm: false
                )
            }
            return "No apps were eligible for automatic background refresh. Open Vela to review."
        }

        return "Prepared refresh queue for \(queue.count) apps in Vela. Open Vela to confirm renewal on device."
    }

    private func checkCancelled(
        _ cancelState: OSAllocatedUnfairLock<RefreshCancellationState>
    ) throws {
        if let reason = cancelState.withLock({ $0.reason }) {
            throw reason == .timeout ? VelaIntentError.timedOut : VelaIntentError.cancelledByUser
        }
        try Task.checkCancellation()
    }
}

private struct RefreshCancellationState: Sendable {
    var reason: IntentCancellationReason?
    var activeTask: Task<LocalizedStringResource, Error>?
}

/// Background App Intent checking which visible managed apps expire soonest in Vela.
public struct CheckExpiryIntent: AppIntent {
    public static let title: LocalizedStringResource = "Check App Expiration"
    public static let description = IntentDescription(
        LocalizedStringResource(
            "Checks which managed apps expire soonest in Vela.",
            comment: "Shortcuts description for Check App Expiration intent."
        )
    )
    public static var supportedModes: IntentModes { .background }

    @Dependency private var store: VelaIntentStore

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let installed = store.expiringInstalledRecords()
        guard let soonest = installed.first else {
            return .result(
                dialog: IntentDialog(
                    LocalizedStringResource(
                        "No managed device apps are currently tracked in Vela.",
                        comment: "Siri dialog when no installed apps exist for expiration check."
                    )
                )
            )
        }

        guard let expiryDate = soonest.effectiveExpiryDate else {
            return .result(
                dialog: IntentDialog(
                    LocalizedStringResource(
                        "Tracked apps in Vela do not have a verified expiration date yet.",
                        comment: "Siri dialog when installed apps have unknown expiration dates."
                    )
                )
            )
        }

        let formattedDate = expiryDate.formatted(date: .abbreviated, time: .shortened)
        let totalCount = installed.count
        return .result(
            dialog: IntentDialog(
                LocalizedStringResource(
                    "\(soonest.displayName) expires soonest on \(formattedDate). Vela is tracking \(totalCount) installed apps.",
                    comment: "Siri dialog summarizing the soonest expiring app and total tracked count."
                )
            )
        )
    }
}
