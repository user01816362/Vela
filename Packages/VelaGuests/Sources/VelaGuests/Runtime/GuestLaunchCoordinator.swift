import Foundation
import VelaCore

private struct InFlightLaunchState: Sendable {
    let launchToken: UUID
    let containerID: UUID
    let containerName: String
    let appID: UUID
    let sceneIdentifier: String
    var pendingURL: URL?
}

/// Coordinates guest app launches with:
/// - Trust boundary enforcement (`.trustedOwnedFixtureOnly` default, never loading untrusted code into a credential-bearing process)
/// - Separate entitlement & signing-test checks vs launch confirmation
/// - Immutable container UUID resolution without silent Personal fallback
/// - Single-writer `ContainerLease` across scenes, existing-window reuse, and double-tap/inbound-link deduplication
/// - Crash-loop protection without automatic relaunch loops
public actor GuestLaunchCoordinator {
    public nonisolated let containerStore: GuestContainerStore
    public nonisolated let crashTracker: GuestCrashTracker
    public private(set) var trustPolicy: GuestTrustPolicy

    private var activeLeasesByContainer: [UUID: ContainerLease] = [:]
    private var activeContainerByScene: [String: UUID] = [:]
    private var inFlightByContainer: [UUID: InFlightLaunchState] = [:]

    public init(
        containerStore: GuestContainerStore,
        crashTracker: GuestCrashTracker = GuestCrashTracker(),
        trustPolicy: GuestTrustPolicy = .trustedOwnedFixtureOnly
    ) {
        self.containerStore = containerStore
        self.crashTracker = crashTracker
        self.trustPolicy = trustPolicy
    }

    public func setTrustPolicy(_ policy: GuestTrustPolicy) {
        self.trustPolicy = policy
    }

    /// Requests a guest launch for a specific immutable `containerID` on `sceneIdentifier`.
    /// Call `completeInFlightLaunch(...)` or `recordLaunchCrash(...)` after handoff finishes.
    public func beginLaunch(
        fixture: GuestFixtureDescriptor,
        containerID: UUID,
        sceneIdentifier: String,
        readiness: HostRuntimeReadiness,
        inboundURL: URL? = nil,
        now: Date = Date()
    ) async -> GuestLaunchOutcome {
        // 1. Trust boundary check FIRST — never load untrusted code into a credential-bearing host process.
        if let trustFailure = validateTrustBoundary(fixture: fixture, readiness: readiness) {
            return trustFailure
        }

        // 2. Host & extension entitlement readiness (kept strictly distinct from signing test library result).
        if !readiness.hostEntitlementsValid || !readiness.extensionEntitlementsValid {
            let reason = readiness.blockingReason
                ?? "Host or VelaLiveProcess entitlements are missing required guest runtime permissions."
            return .blockedByEntitlements(
                reason: reason,
                signingTestPassedSeparately: readiness.signingTestLibraryPassed
            )
        }

        // 3. Resolve container strictly by immutable UUID (never silently substitute Personal).
        let resolved = await containerStore.resolveForLaunch(containerID: containerID)
        let container: GuestContainer
        switch resolved {
        case .ready(let found):
            container = found
        case .missingLocation(_, let containerName, _, let canReconnect, let canChooseAnother):
            return .blockedByMissingData(
                containerName: containerName,
                canReconnect: canReconnect,
                canChooseAnother: canChooseAnother
            )
        case .deletedOrUnknown:
            return .blockedByMissingData(
                containerName: "Unavailable Data Container",
                canReconnect: false,
                canChooseAnother: true
            )
        }

        // 4. Crash-loop guard (zero automatic relaunch loops).
        let crashState = await crashTracker.state(for: fixture.appID, containerID: container.id)
        if crashState.isCrashLoopGuarded {
            return .blockedByCrashLoop(state: crashState)
        }

        // 5. Deduplicate double-tap Run and inbound link races while a launch is already opening.
        if var opening = inFlightByContainer[container.id] {
            if let inboundURL, opening.pendingURL == nil {
                opening.pendingURL = inboundURL
                inFlightByContainer[container.id] = opening
            }
            return .deduplicatedInFlight(containerID: container.id, queuedURL: opening.pendingURL)
        }

        // 6. Reuse existing window / single-writer lease if the exact same container is already active.
        if var existingLease = activeLeasesByContainer[container.id] {
            if let inboundURL {
                existingLease.deliveredURLs.append(inboundURL)
                activeLeasesByContainer[container.id] = existingLease
            }
            return .reusedExistingWindow(lease: existingLease, deliveredPendingURL: inboundURL)
        }

        // 7. Single-writer conflict on the same scene: check both active and in-flight launches.
        if let occupyingContainerID = activeContainerByScene[sceneIdentifier],
           let occupyingLease = activeLeasesByContainer[occupyingContainerID] {
            return .blockedByBusySession(
                activeContainerName: occupyingLease.containerName,
                activeSceneIdentifier: occupyingLease.sceneIdentifier,
                canCancel: true
            )
        }
        if let inFlightOnScene = inFlightByContainer.values.first(where: {
            $0.sceneIdentifier == sceneIdentifier && $0.containerID != container.id
        }) {
            return .blockedByBusySession(
                activeContainerName: inFlightOnScene.containerName,
                activeSceneIdentifier: inFlightOnScene.sceneIdentifier,
                canCancel: true
            )
        }

        // Reserve in-flight slot synchronously on this actor before awaiting container lock.
        let launchToken = UUID()
        inFlightByContainer[container.id] = InFlightLaunchState(
            launchToken: launchToken,
            containerID: container.id,
            containerName: container.name,
            appID: fixture.appID,
            sceneIdentifier: sceneIdentifier,
            pendingURL: inboundURL
        )

        await containerStore.setSessionLock(true, for: container.id, usedAt: now)

        // Re-verify in-flight ownership and scene availability after suspension point.
        guard let inFlight = inFlightByContainer[container.id],
              inFlight.launchToken == launchToken else {
            if activeLeasesByContainer[container.id] == nil, inFlightByContainer[container.id] == nil {
                await containerStore.setSessionLock(false, for: container.id)
            }
            return .blockedByBusySession(
                activeContainerName: container.name,
                activeSceneIdentifier: sceneIdentifier,
                canCancel: true
            )
        }
        if let occupyingContainerID = activeContainerByScene[sceneIdentifier] {
            inFlightByContainer.removeValue(forKey: container.id)
            await containerStore.setSessionLock(false, for: container.id)
            let occupyingName = activeLeasesByContainer[occupyingContainerID]?.containerName ?? container.name
            return .blockedByBusySession(
                activeContainerName: occupyingName,
                activeSceneIdentifier: sceneIdentifier,
                canCancel: true
            )
        }

        let delivered = inFlight.pendingURL.map { [$0] } ?? []
        let lease = ContainerLease(
            appID: fixture.appID,
            containerID: container.id,
            containerName: container.name,
            sceneIdentifier: sceneIdentifier,
            acquiredAt: now,
            deliveredURLs: delivered
        )
        activeLeasesByContainer[container.id] = lease
        activeContainerByScene[sceneIdentifier] = container.id
        inFlightByContainer.removeValue(forKey: container.id)

        return .launched(
            lease: lease,
            signingTestLibraryVerifiedSeparately: readiness.signingTestLibraryPassed
        )
    }

    /// Starts an explicit opening window for tests/runtime flows where launch handoff is asynchronous,
    /// allowing double-tap `Run` + inbound URL races to coalesce into one launch and one URL delivery.
    public func stageOpeningLaunch(
        fixture: GuestFixtureDescriptor,
        containerID: UUID,
        sceneIdentifier: String,
        readiness: HostRuntimeReadiness,
        inboundURL: URL? = nil
    ) async -> GuestLaunchOutcome? {
        if let trustFailure = validateTrustBoundary(fixture: fixture, readiness: readiness) {
            return trustFailure
        }
        if !readiness.hostEntitlementsValid || !readiness.extensionEntitlementsValid {
            return .blockedByEntitlements(
                reason: readiness.blockingReason ?? "Missing required entitlements.",
                signingTestPassedSeparately: readiness.signingTestLibraryPassed
            )
        }
        if var existing = inFlightByContainer[containerID] {
            if let inboundURL, existing.pendingURL == nil {
                existing.pendingURL = inboundURL
                inFlightByContainer[containerID] = existing
            }
            return .deduplicatedInFlight(containerID: containerID, queuedURL: existing.pendingURL)
        }
        if let occupyingContainerID = activeContainerByScene[sceneIdentifier],
           occupyingContainerID != containerID,
           let occupyingLease = activeLeasesByContainer[occupyingContainerID] {
            return .blockedByBusySession(
                activeContainerName: occupyingLease.containerName,
                activeSceneIdentifier: occupyingLease.sceneIdentifier,
                canCancel: true
            )
        }
        if let otherInFlight = inFlightByContainer.values.first(where: {
            $0.sceneIdentifier == sceneIdentifier && $0.containerID != containerID
        }) {
            return .blockedByBusySession(
                activeContainerName: otherInFlight.containerName,
                activeSceneIdentifier: otherInFlight.sceneIdentifier,
                canCancel: true
            )
        }
        inFlightByContainer[containerID] = InFlightLaunchState(
            launchToken: UUID(),
            containerID: containerID,
            containerName: fixture.appName,
            appID: fixture.appID,
            sceneIdentifier: sceneIdentifier,
            pendingURL: inboundURL
        )
        return nil
    }

    /// Finalizes a staged opening launch after authorization completes, returning one lease
    /// with at most one delivered pending URL.
    public func finalizeStagedLaunch(
        containerID: UUID,
        fixture: GuestFixtureDescriptor,
        readiness: HostRuntimeReadiness,
        now: Date = Date()
    ) async -> GuestLaunchOutcome {
        guard let staged = inFlightByContainer.removeValue(forKey: containerID) else {
            return .blockedByMissingData(containerName: "Staged Launch", canReconnect: false, canChooseAnother: true)
        }
        return await beginLaunch(
            fixture: fixture,
            containerID: staged.containerID,
            sceneIdentifier: staged.sceneIdentifier,
            readiness: readiness,
            inboundURL: staged.pendingURL,
            now: now
        )
    }

    /// Confirms actual observed guest execution (distinct from signing test library check).
    public func confirmLaunchObserved(
        appID: UUID,
        containerID: UUID,
        version: String,
        at timestamp: Date = Date()
    ) async -> GuestCrashState {
        await crashTracker.recordSuccessfulLaunch(
            appID: appID,
            containerID: containerID,
            version: version,
            at: timestamp
        )
    }

    /// Records a crash at a specific launch stage, releases the active lease without modifying
    /// container data, and returns recovery options without auto-relaunching.
    public func recordCrash(
        appID: UUID,
        containerID: UUID,
        containerName: String,
        stage: String,
        version: String
    ) async -> GuestLaunchOutcome {
        await releaseLease(for: containerID)
        let crashState = await crashTracker.recordFailure(
            appID: appID,
            containerID: containerID,
            stage: stage,
            version: version
        )
        return .crashedAtStage(
            stage: stage,
            containerName: containerName,
            version: version,
            crashState: crashState
        )
    }

    public func releaseLease(for containerID: UUID) async {
        inFlightByContainer.removeValue(forKey: containerID)
        if let lease = activeLeasesByContainer.removeValue(forKey: containerID) {
            if activeContainerByScene[lease.sceneIdentifier] == containerID {
                activeContainerByScene.removeValue(forKey: lease.sceneIdentifier)
            }
        }
        await containerStore.setSessionLock(false, for: containerID)
    }

    public func activeLease(for containerID: UUID) -> ContainerLease? {
        activeLeasesByContainer[containerID]
    }

    public func allActiveLeases() -> [ContainerLease] {
        activeLeasesByContainer.values.sorted { $0.acquiredAt < $1.acquiredAt }
    }

    private func validateTrustBoundary(
        fixture: GuestFixtureDescriptor,
        readiness: HostRuntimeReadiness
    ) -> GuestLaunchOutcome? {
        switch trustPolicy {
        case .trustedOwnedFixtureOnly:
            guard fixture.isTrustedOwnedFixture else {
                return .blockedByTrustBoundary(
                    policy: .trustedOwnedFixtureOnly,
                    reason: "Guest execution is restricted to trusted owned fixtures until host/guest process isolation is verified on hardware. Vela never loads untrusted code into a credential-bearing process."
                )
            }
            return nil
        case .verifiedIsolated:
            guard readiness.guestProcessIsolationProven else {
                return .blockedByTrustBoundary(
                    policy: .verifiedIsolated,
                    reason: "Verified guest process isolation has not been proven on this device yet."
                )
            }
            return nil
        }
    }
}
