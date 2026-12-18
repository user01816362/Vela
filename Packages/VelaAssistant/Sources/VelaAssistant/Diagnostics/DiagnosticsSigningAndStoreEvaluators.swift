import Foundation
import VelaCore
import VelaSigning

enum DiagnosticsSigningAndStoreEvaluators: Sendable {
    static func evaluateGuest(
        input: HelpDiagnosticInput,
        appName: String
    ) -> DiagnosticScenarioDraft? {
        let reportTestPassed = input.readinessReport?.evidence.contains {
            $0.key == "test_library_validation" && $0.status == .verified
        } ?? false
        let reportLaunchFailed = input.readinessReport?.evidence.contains {
            $0.key == "guest_launch" && $0.status == .failed
        } ?? false

        if let guest = input.guest {
            let target: VelaRouteTarget = (guest.appID ?? input.app?.id).map { .libraryApp(appID: $0) }
                ?? .contextualHelp(anchorAppID: input.app?.id, anchorJobID: input.job?.id)
            let testPassed = guest.testLibraryPassed ?? reportTestPassed

            if guest.launchStatus == .crashedOnLaunch || guest.launchStatus == .crashLoopDetected {
                let headline = testPassed
                    ? "The signing test passed. \(appName) stopped during launch. The cause is still unknown."
                    : "\(appName) stopped during launch. The cause is still unknown."
                var explanation = "A passing signing test does not prove a specific guest can launch, and Vela will not guess an unverified crash cause."
                if guest.launchStatus == .crashLoopDetected || guest.consecutiveCrashCount >= 2 {
                    explanation += " Repeated crashes paused automatic relaunch so you can recover safely."
                }
                if guest.hasStaleContainerLink {
                    explanation += " The linked data container is stale; choose a data container explicitly."
                }
                return DiagnosticScenarioDraft(
                    headline: headline,
                    explanation: explanation,
                    actions: [HelpNavigationAction(id: "open-guest-detail", title: "Review guest details", target: target)],
                    category: .guestLaunchCrash,
                    confidence: .unknown
                )
            }
            if guest.launchStatus == .blockedByIsolation || guest.credentialGroupIsolated == false {
                return DiagnosticScenarioDraft(
                    headline: "\(appName) cannot launch because an isolated credential group could not be allocated.",
                    explanation: "Vela stopped launch instead of reusing another app’s credential group.",
                    actions: [HelpNavigationAction(id: "review-guest-isolation", title: "Review guest details", target: target)],
                    category: .guestIsolation,
                    confidence: .verified
                )
            }
            if guest.launchStatus == .staleContainerLink || guest.hasStaleContainerLink {
                return DiagnosticScenarioDraft(
                    headline: "\(appName)’s selected data container link is stale.",
                    explanation: "Choose a data container explicitly before launching. Vela will not silently open another data set.",
                    actions: [HelpNavigationAction(id: "select-container", title: "Choose data container", target: target)],
                    category: .guestIsolation,
                    confidence: .verified
                )
            }
        }
        if reportLaunchFailed {
            let headline = reportTestPassed
                ? "The signing test passed. \(appName) stopped during launch. The cause is still unknown."
                : "\(appName) stopped during launch. The cause is still unknown."
            let target: VelaRouteTarget = input.app.map { .libraryApp(appID: $0.id) }
                ?? .contextualHelp(anchorAppID: nil, anchorJobID: input.job?.id)
            return DiagnosticScenarioDraft(
                headline: headline,
                explanation: "A passing test library does not prove this specific guest launches, and no verified crash cause is recorded.",
                actions: [HelpNavigationAction(id: "open-guest-detail", title: "Review guest details", target: target)],
                category: .guestLaunchCrash,
                confidence: .unknown
            )
        }
        return nil
    }

    static func evaluateSigningBlockers(input: HelpDiagnosticInput) -> DiagnosticScenarioDraft? {
        if let job = input.job, case .waitingForKey = job.waitReason {
            return DiagnosticScenarioDraft(
                headline: "Vela recognizes this certificate, but this device needs access to its signing key.",
                explanation: "Import a matching password-protected PKCS#12 identity with its private key to continue.",
                actions: [
                    HelpNavigationAction(
                        id: "choose-identity",
                        title: "Choose signing identity",
                        target: .signingIdentity(fingerprint: input.app?.signingCertificateFingerprint)
                    ),
                ],
                category: .credentialMissing,
                confidence: .verified
            )
        }
        guard let blocker = input.readinessReport?.blockers.first else { return nil }
        let fallbackRoute = blocker.routeTarget
            ?? input.app.map { .libraryApp(appID: $0.id) }
            ?? .signingIdentity(fingerprint: input.app?.signingCertificateFingerprint)

        switch blocker.failedCheck {
        case "private_key_missing", "identity_missing":
            return DiagnosticScenarioDraft(
                headline: blocker.plainLanguageReason,
                explanation: "An embedded profile or public certificate cannot supply the private key. \(blocker.correctiveAction)",
                actions: [HelpNavigationAction(id: "choose-identity", title: "Choose signing identity", target: fallbackRoute)],
                category: .credentialMissing,
                confidence: .verified
            )
        case "trust_check_offline":
            return DiagnosticScenarioDraft(
                headline: "Certificate status could not be checked while offline.",
                explanation: "Your saved identity is unchanged and has not been marked revoked. Retry the check when online.",
                actions: [HelpNavigationAction(id: "review-identity", title: "Review signing identity", target: fallbackRoute)],
                category: .trustOffline,
                confidence: .unknown
            )
        case "profile_expired", "certificate_expired", "certificate_revoked", "profile_certificate_mismatch":
            return DiagnosticScenarioDraft(
                headline: blocker.plainLanguageReason,
                explanation: blocker.correctiveAction,
                actions: [HelpNavigationAction(id: "review-identity", title: "Review signing identity", target: fallbackRoute)],
                category: .credentialExpiredOrRevoked,
                confidence: .verified
            )
        default:
            var explanation = "Target: \(blocker.targetName) (\(blocker.failedCheck)). \(blocker.correctiveAction)"
            if blocker.failedCheck == "host_get_task_allow" || blocker.failedCheck == "extension_get_task_allow" {
                explanation += " Re-importing a signing key cannot change an installed entitlement."
            } else if blocker.failedCheck == "jit_required" {
                explanation += " A paid signing certificate alone does not provide runtime JIT."
            }
            return DiagnosticScenarioDraft(
                headline: blocker.plainLanguageReason,
                explanation: explanation,
                actions: [HelpNavigationAction(id: "inspect-entitlements", title: "Inspect details", target: fallbackRoute)],
                category: .entitlementMismatch,
                confidence: .verified
            )
        }
    }

    static func evaluateStore(
        store: StoreHelpSnapshot,
        appName: String,
        app: AppRecord?
    ) -> DiagnosticScenarioDraft? {
        let storeTarget: VelaRouteTarget = store.sourceID.map {
            .storeListing(sourceID: $0, bundleIdentifier: store.bundleIdentifier)
        } ?? app.map { .libraryApp(appID: $0.id) } ?? .settings(section: "appleAccounts")

        switch store.retrievalState {
        case .appStoreHandoffOnly:
            return DiagnosticScenarioDraft(
                headline: "Direct IPA retrieval is unavailable for \(appName).",
                explanation: "Use Open in App Store instead. Vela does not report a Store handoff as a local download.",
                actions: [HelpNavigationAction(id: "open-store-listing", title: "View Store listing", target: storeTarget)],
                category: .storeRetrieval,
                confidence: .verified
            )
        case .testFlightHandoffOnly:
            return DiagnosticScenarioDraft(
                headline: "Direct IPA retrieval is unavailable for \(appName).",
                explanation: "Use Open in TestFlight instead. Vela does not report a TestFlight handoff as a local download.",
                actions: [HelpNavigationAction(id: "open-store-listing", title: "View Store listing", target: storeTarget)],
                category: .storeRetrieval,
                confidence: .verified
            )
        case .sourceStale:
            return DiagnosticScenarioDraft(
                headline: "The source feed for \(appName) needs a refresh.",
                explanation: "Refresh the source feed and review domain or version changes before trusting an update.",
                actions: [HelpNavigationAction(id: "open-source", title: "Review source", target: storeTarget)],
                category: .storeRetrieval,
                confidence: .verified
            )
        case .digestMismatch:
            return DiagnosticScenarioDraft(
                headline: "The downloaded file for \(appName) did not match the source digest.",
                explanation: "Vela stopped import to protect your device. Re-download from the verified source.",
                actions: [HelpNavigationAction(id: "open-source", title: "Review source", target: storeTarget)],
                category: .storeRetrieval,
                confidence: .verified
            )
        case .accountMismatch:
            return DiagnosticScenarioDraft(
                headline: "This download belongs to a different Apple Account.",
                explanation: "Queued downloads stay bound to their originating account. Switch accounts or start a fresh request.",
                actions: [HelpNavigationAction(id: "open-accounts", title: "Review accounts", target: .settings(section: "appleAccounts"))],
                category: .storeRetrieval,
                confidence: .verified
            )
        case .pausedOrSkippedVersion:
            let ver = store.skippedOrPausedVersion ?? "this version"
            let target = app.map { VelaRouteTarget.libraryApp(appID: $0.id) } ?? storeTarget
            return DiagnosticScenarioDraft(
                headline: "Updates for \(appName) are paused or skipped for \(ver).",
                explanation: "Choose Resume Updates on the app detail screen when you want to check for newer releases again.",
                actions: [HelpNavigationAction(id: "resume-updates", title: "Open app detail", target: target)],
                category: .storeRetrieval,
                confidence: .verified
            )
        case .available, .unknown:
            return nil
        }
    }
}
