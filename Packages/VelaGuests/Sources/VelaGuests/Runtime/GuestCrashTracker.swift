import Foundation
import VelaCore

public struct GuestCrashScopeKey: Sendable, Codable, Hashable {
    public let appID: UUID
    public let containerID: UUID

    public init(appID: UUID, containerID: UUID) {
        self.appID = appID
        self.containerID = containerID
    }
}

/// Tracks guest launch success separately from failed launch stages, activates a crash-loop guard
/// after consecutive failures, preserves original container data, and NEVER auto-relaunches.
public actor GuestCrashTracker {
    public nonisolated let crashLoopThreshold: Int
    private var states: [GuestCrashScopeKey: GuestCrashState] = [:]
    private let fileStore: AtomicFileStore?
    private let persistencePath: String

    public init(
        crashLoopThreshold: Int = 2,
        fileStore: AtomicFileStore? = nil,
        persistencePath: String = "Guests/crash-tracker.json"
    ) {
        self.crashLoopThreshold = max(2, crashLoopThreshold)
        self.fileStore = fileStore
        self.persistencePath = persistencePath
    }

    public func loadPersisted() async {
        guard let fileStore else { return }
        guard let loaded = try? await fileStore.load([GuestCrashState].self, from: persistencePath),
              let records = loaded.value else {
            return
        }
        states = [:]
        for record in records {
            let key = GuestCrashScopeKey(appID: record.appID, containerID: record.containerID)
            states[key] = record
        }
    }

    /// Records a verified guest launch (distinct from a signing test library check).
    @discardableResult
    public func recordSuccessfulLaunch(
        appID: UUID,
        containerID: UUID,
        version: String,
        at timestamp: Date = Date()
    ) async -> GuestCrashState {
        let key = GuestCrashScopeKey(appID: appID, containerID: containerID)
        let updated = GuestCrashState(
            appID: appID,
            containerID: containerID,
            lastSuccessfulLaunchAt: timestamp,
            lastSuccessfulVersion: version,
            consecutiveFailureCount: 0,
            lastFailedStage: nil,
            lastFailedVersion: nil,
            isCrashLoopGuarded: false,
            recoveryOptions: [.startWithNewData, .restorePreviousVersion, .viewDiagnostics],
            autoRelaunchPermitted: false
        )
        states[key] = updated
        await persist()
        return updated
    }

    /// Records a failed launch stage while preserving `lastSuccessfulLaunchAt` and `lastSuccessfulVersion`.
    /// Never schedules or authorizes an automatic relaunch.
    @discardableResult
    public func recordFailure(
        appID: UUID,
        containerID: UUID,
        stage: String,
        version: String
    ) async -> GuestCrashState {
        let key = GuestCrashScopeKey(appID: appID, containerID: containerID)
        let prior = states[key]
        let nextFailures = (prior?.consecutiveFailureCount ?? 0) + 1
        let guarded = nextFailures >= crashLoopThreshold

        let updated = GuestCrashState(
            appID: appID,
            containerID: containerID,
            lastSuccessfulLaunchAt: prior?.lastSuccessfulLaunchAt,
            lastSuccessfulVersion: prior?.lastSuccessfulVersion,
            consecutiveFailureCount: nextFailures,
            lastFailedStage: stage,
            lastFailedVersion: version,
            isCrashLoopGuarded: guarded,
            recoveryOptions: [.startWithNewData, .restorePreviousVersion, .viewDiagnostics],
            autoRelaunchPermitted: false
        )
        states[key] = updated
        await persist()
        return updated
    }

    /// Explicitly clears the crash-loop guard only after user-selected recovery action.
    public func clearCrashLoopGuard(appID: UUID, containerID: UUID) async {
        let key = GuestCrashScopeKey(appID: appID, containerID: containerID)
        guard let prior = states[key] else { return }
        states[key] = GuestCrashState(
            appID: appID,
            containerID: containerID,
            lastSuccessfulLaunchAt: prior.lastSuccessfulLaunchAt,
            lastSuccessfulVersion: prior.lastSuccessfulVersion,
            consecutiveFailureCount: 0,
            lastFailedStage: prior.lastFailedStage,
            lastFailedVersion: prior.lastFailedVersion,
            isCrashLoopGuarded: false,
            recoveryOptions: [.startWithNewData, .restorePreviousVersion, .viewDiagnostics],
            autoRelaunchPermitted: false
        )
        await persist()
    }

    public func state(for appID: UUID, containerID: UUID) -> GuestCrashState {
        let key = GuestCrashScopeKey(appID: appID, containerID: containerID)
        return states[key] ?? GuestCrashState(appID: appID, containerID: containerID)
    }

    public func isCrashLoopGuarded(appID: UUID, containerID: UUID) -> Bool {
        state(for: appID, containerID: containerID).isCrashLoopGuarded
    }

    private func persist() async {
        guard let fileStore else { return }
        try? await fileStore.save(Array(states.values), to: persistencePath)
    }
}
