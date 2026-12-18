import Foundation
import Testing
import VelaCore
@testable import VelaGuests

@Suite("LiveContainer & JITLess · Launch Leases, Trust Boundary, and Crash Loop Guard")
struct RuntimeLaunchAndCrashTests {
    @Test("Trust boundary defaults to trustedOwnedFixtureOnly; signing test pass stays separate from entitlements & launch")
    func trustBoundaryAndEntitlementSeparation() async {
        let appID = UUID()
        let store = GuestContainerStore()
        let container = await store.ensureDefaultContainer(for: appID)
        let coordinator = GuestLaunchCoordinator(containerStore: store)

        #expect(await coordinator.trustPolicy == .trustedOwnedFixtureOnly)

        let untrustedApp = GuestFixtureDescriptor(
            appID: appID,
            bundleIdentifier: "com.thirdparty.untrusted",
            appName: "Untrusted App",
            versionDisplay: "1.0",
            isTrustedOwnedFixture: false
        )
        let readyHost = HostRuntimeReadiness(
            hostEntitlementsValid: true,
            extensionEntitlementsValid: true,
            signingTestLibraryPassed: true,
            guestProcessIsolationProven: false
        )

        let trustBlocked = await coordinator.beginLaunch(
            fixture: untrustedApp,
            containerID: container.id,
            sceneIdentifier: "scene-main",
            readiness: readyHost
        )
        guard case .blockedByTrustBoundary(let policy, _) = trustBlocked else {
            Issue.record("Untrusted guest must be blocked under trustedOwnedFixtureOnly policy.")
            return
        }
        #expect(policy == .trustedOwnedFixtureOnly)

        // Signing test library pass alone never overrides missing host/extension entitlements
        let ownedFixture = GuestFixtureDescriptor(
            appID: appID,
            bundleIdentifier: "app.vela.fixture",
            appName: "Vela Fixture",
            versionDisplay: "1.0 (1)",
            isTrustedOwnedFixture: true
        )
        let badEntitlements = HostRuntimeReadiness(
            hostEntitlementsValid: false,
            extensionEntitlementsValid: true,
            signingTestLibraryPassed: true,
            guestProcessIsolationProven: false,
            blockingReason: "Host is missing get-task-allow."
        )
        let entitlementBlocked = await coordinator.beginLaunch(
            fixture: ownedFixture,
            containerID: container.id,
            sceneIdentifier: "scene-main",
            readiness: badEntitlements
        )
        guard case .blockedByEntitlements(_, let signingTestPassedSeparately) = entitlementBlocked else {
            Issue.record("Missing host entitlement must block launch even if signing test library passed.")
            return
        }
        #expect(signingTestPassedSeparately)
    }

    @Test("Single-writer lease across scenes, window reuse, double-tap + inbound link dedup, and crash-loop guard without auto-relaunch")
    func leasesDoubleTapDedupAndCrashLoopGuard() async throws {
        let appID = UUID()
        let store = GuestContainerStore()
        let personal = await store.ensureDefaultContainer(for: appID)
        let work = try await store.createContainer(for: appID, name: "Work")
        let coordinator = GuestLaunchCoordinator(containerStore: store)

        let fixture = GuestFixtureDescriptor(
            appID: appID,
            bundleIdentifier: "app.vela.fixture",
            appName: "Atlas",
            versionDisplay: "2.1 (88)",
            isTrustedOwnedFixture: true
        )
        let readiness = HostRuntimeReadiness(
            hostEntitlementsValid: true,
            extensionEntitlementsValid: true,
            signingTestLibraryPassed: true
        )
        let linkURL = try #require(URL(string: "vela://app/\(appID.uuidString)"))

        // Double-tap Run + inbound URL while opening coalesces into ONE launch and ONE URL delivery
        let stage1 = await coordinator.stageOpeningLaunch(
            fixture: fixture,
            containerID: work.id,
            sceneIdentifier: "scene-1",
            readiness: readiness
        )
        #expect(stage1 == nil)

        let secondTapWithURL = await coordinator.stageOpeningLaunch(
            fixture: fixture,
            containerID: work.id,
            sceneIdentifier: "scene-1",
            readiness: readiness,
            inboundURL: linkURL
        )
        guard case .deduplicatedInFlight(let dedupID, let queuedURL) = secondTapWithURL else {
            Issue.record("Second Run tap + inbound link must deduplicate into in-flight launch.")
            return
        }
        #expect(dedupID == work.id)
        #expect(queuedURL == linkURL)

        let finalized = await coordinator.finalizeStagedLaunch(
            containerID: work.id,
            fixture: fixture,
            readiness: readiness
        )
        guard case .launched(let lease, _) = finalized else {
            Issue.record("Expected finalized launch to acquire single-writer lease.")
            return
        }
        #expect(lease.deliveredURLs == [linkURL])

        // Re-launching the SAME container reuses existing window
        let reused = await coordinator.beginLaunch(
            fixture: fixture,
            containerID: work.id,
            sceneIdentifier: "scene-1",
            readiness: readiness
        )
        guard case .reusedExistingWindow(let reusedLease, _) = reused else {
            Issue.record("Expected same container launch to reuse existing window.")
            return
        }
        #expect(reusedLease.id == lease.id)

        // Launching a DIFFERENT container on the same busy scene reports active session with Cancel
        let busy = await coordinator.beginLaunch(
            fixture: fixture,
            containerID: personal.id,
            sceneIdentifier: "scene-1",
            readiness: readiness
        )
        guard case .blockedByBusySession(let activeName, _, let canCancel) = busy else {
            Issue.record("Busy scene must block conflicting container and name active session.")
            return
        }
        #expect(activeName == "Work")
        #expect(canCancel)

        // Record one observed success, then two consecutive crashes -> crash-loop guard activates without auto-relaunch
        let okDate = Date(timeIntervalSince1970: 1_765_000_000)
        _ = await coordinator.confirmLaunchObserved(appID: appID, containerID: work.id, version: "2.1 (88)", at: okDate)
        _ = await coordinator.recordCrash(appID: appID, containerID: work.id, containerName: "Work", stage: "dyld_load", version: "2.2 (90)")
        let secondCrash = await coordinator.recordCrash(appID: appID, containerID: work.id, containerName: "Work", stage: "dyld_load", version: "2.2 (90)")

        guard case .crashedAtStage(let stage, _, _, let crashState) = secondCrash else {
            Issue.record("Expected crashedAtStage outcome.")
            return
        }
        #expect(stage == "dyld_load")
        #expect(crashState.lastSuccessfulLaunchAt == okDate)
        #expect(crashState.lastSuccessfulVersion == "2.1 (88)")
        #expect(crashState.isCrashLoopGuarded)
        #expect(!crashState.autoRelaunchPermitted)
        #expect(crashState.recoveryOptions == [.startWithNewData, .restorePreviousVersion, .viewDiagnostics])

        let blockedLoop = await coordinator.beginLaunch(
            fixture: fixture,
            containerID: work.id,
            sceneIdentifier: "scene-1",
            readiness: readiness
        )
        guard case .blockedByCrashLoop(let loopState) = blockedLoop else {
            Issue.record("Subsequent launch must be blocked by crash-loop guard.")
            return
        }
        #expect(!loopState.autoRelaunchPermitted)
    }
}
