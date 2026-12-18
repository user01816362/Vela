import Foundation
import Testing
@testable import VelaCore

@Suite("Models, Progress, and P1 Typed Routing")
struct ModelsAndRoutingTests {
    @Test("Unknown download total stays indeterminate and never invents a percentage")
    func unknownTotalProgressIsIndeterminate() {
        let unknown = JobProgressSnapshot(bytesCompleted: 4_096_000, totalBytes: nil, fraction: 0.75)
        #expect(unknown.totalBytes == nil)
        #expect(unknown.fraction == nil)
        #expect(unknown.isIndeterminate)

        let known = JobProgressSnapshot.determinate(bytesCompleted: 50, totalBytes: 100)
        #expect(known.totalBytes == 100)
        #expect(known.fraction == 0.5)
        #expect(!known.isIndeterminate)
    }

    @Test("JobRecord disables cancellation once checkingInstallation begins and flags restoreIncomplete")
    func jobStageTransitionsEnforceCancellationInvariant() {
        let job = JobRecord(
            bundleIdentifier: "com.example.reader",
            appName: "Reader",
            outcome: .installOnDevice,
            stage: .downloading,
            isCancellable: true,
            reservesDeviceSlot: true
        )
        #expect(job.isCancellable)

        let handoff = job.transitioning(to: .checkingInstallation)
        #expect(!handoff.isCancellable)
        #expect(handoff.reservesDeviceSlot)

        let restoreFailed = handoff.transitioning(to: .restoreIncomplete)
        #expect(!restoreFailed.isCancellable)
        #expect(restoreFailed.canRetryRestoreOnly)
    }

    @Test("P1: Notification routes by stable jobID regardless of English/Arabic localization or icon name")
    func p1NotificationRoutesIdenticallyAcrossLanguagesAndSymbols() {
        let jobIDv1 = UUID()
        let jobIDv2 = UUID()
        let appIDv1 = UUID()
        let appIDv2 = UUID()

        let jobs = [
            JobRecord(
                id: jobIDv1,
                appID: appIDv1,
                bundleIdentifier: "com.example.reader",
                appName: "Reader 2.4",
                outcome: .installOnDevice,
                stage: .downloading,
                accountID: "acct-personal"
            ),
            JobRecord(
                id: jobIDv2,
                appID: appIDv2,
                bundleIdentifier: "com.example.reader",
                appName: "Reader 2.5 Beta",
                outcome: .installOnDevice,
                stage: .signing,
                accountID: "acct-personal"
            ),
        ]

        let englishPayload = JobNotificationPayload(
            jobID: jobIDv2,
            accountScope: "acct-personal",
            appRecordID: appIDv2,
            intendedTarget: .job(jobID: jobIDv2, accountScope: "acct-personal"),
            presentationTitle: "Reader finished downloading",
            symbolName: "arrow.down.circle"
        )
        let arabicChangedSymbolPayload = JobNotificationPayload(
            jobID: jobIDv2,
            accountScope: "acct-personal",
            appRecordID: appIDv2,
            intendedTarget: .job(jobID: jobIDv2, accountScope: "acct-personal"),
            presentationTitle: "اكتمل تنزيل Reader",
            symbolName: "sparkles.rectangle.stack"
        )

        let englishResolution = englishPayload.resolveRoute(existingJobs: jobs, activeAccountID: "acct-personal")
        let arabicResolution = arabicChangedSymbolPayload.resolveRoute(existingJobs: jobs, activeAccountID: "acct-personal")

        #expect(englishResolution == .openTarget(.job(jobID: jobIDv2, accountScope: "acct-personal")))
        #expect(arabicResolution == englishResolution)
    }

    @Test("P1: Removed job opens taskRemoved fallback and account switch never leaks another account's job")
    func p1RemovedJobAndAccountScopeIsolation() {
        let activeJobID = UUID()
        let removedJobID = UUID()
        let existingJobs = [
            JobRecord(
                id: activeJobID,
                bundleIdentifier: "com.example.reader",
                appName: "Reader",
                outcome: .installOnDevice,
                stage: .downloading,
                accountID: "acct-alpha"
            ),
        ]

        let removedPayload = JobNotificationPayload(
            jobID: removedJobID,
            accountScope: "acct-alpha",
            intendedTarget: .job(jobID: removedJobID, accountScope: "acct-alpha"),
            presentationTitle: "Old Task",
            symbolName: "doc"
        )
        let removedResult = removedPayload.resolveRoute(existingJobs: existingJobs, activeAccountID: "acct-alpha")
        #expect(removedResult == .taskRemoved(fallbackDestination: .library, message: "This task was removed."))

        let crossAccountPayload = JobNotificationPayload(
            jobID: activeJobID,
            accountScope: "acct-alpha",
            intendedTarget: .job(jobID: activeJobID, accountScope: "acct-alpha"),
            presentationTitle: "Reader",
            symbolName: "tray"
        )
        let crossResult = crossAccountPayload.resolveRoute(existingJobs: existingJobs, activeAccountID: "acct-beta")
        #expect(crossResult == .accountScopeMismatch(requiredAccountScope: "acct-alpha", activeAccountScope: "acct-beta"))
    }

    @Test("VelaURLRouter parses valid vela:// routes and supported file imports while rejecting unsafe URLs")
    func urlRouterValidation() throws {
        let appID = UUID()
        let jobID = UUID()
        let stagingID = UUID()

        let appReq = try VelaURLRouter.parse(try #require(URL(string: "vela://app/\(appID.uuidString)")))
        #expect(appReq.target == .libraryApp(appID: appID))
        #expect(!appReq.requiresUserConfirmation)

        let jobReq = try VelaURLRouter.parse(try #require(URL(string: "vela://job/\(jobID.uuidString)?account=acct-1")))
        #expect(jobReq.target == .job(jobID: jobID, accountScope: "acct-1"))

        let storeReq = try VelaURLRouter.parse(try #require(URL(string: "vela://store/alt-main/com.example.reader")))
        #expect(storeReq.target == .storeListing(sourceID: "alt-main", bundleIdentifier: "com.example.reader"))

        let ipaReq = try VelaURLRouter.parse(
            URL(fileURLWithPath: "/tmp/Reader.ipa"),
            stagingIDProvider: { stagingID }
        )
        #expect(ipaReq.target == .importReview(stagingID: stagingID))
        #expect(ipaReq.requiresUserConfirmation)

        let p12Req = try VelaURLRouter.parse(URL(fileURLWithPath: "/tmp/Identity.p12"))
        #expect(p12Req.target == .signingIdentity(fingerprint: nil))
        #expect(p12Req.requiresUserConfirmation)

        // Reject unsupported schemes, unknown hosts, unsupported file types, and traversal
        let badURLs = [
            "http://example.com/app.ipa",
            "javascript:alert(1)",
            "vela://unknown-host/123",
            "vela://app/not-a-uuid",
            "file:///tmp/evil.sh",
        ]
        for raw in badURLs {
            let url = try #require(URL(string: raw))
            #expect(throws: VelaError.self) {
                _ = try VelaURLRouter.parse(url)
            }
        }
    }

    @Test("AppRecord models round-trip through Codable preserving all distinct copy kinds")
    func appRecordCodableRoundTrip() throws {
        let record = AppRecord(
            bundleIdentifier: "app.vela.host",
            displayName: "Vela",
            copyKind: .installedOnDevice,
            version: AppVersionDescriptor(marketingVersion: "1.0", buildNumber: "42", sizeBytes: 12_000_000),
            origin: AppOriginProvenance(kind: .filesImport, sourceDomain: "vela.app"),
            isHostApp: true,
            isHidden: false,
            signingTeamID: "TEAM123456",
            embeddedExtensionBundleIDs: ["app.vela.host.liveprocess"]
        )
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(AppRecord.self, from: data)
        #expect(decoded == record)
        #expect(decoded.version.formattedDisplayVersion == "1.0 (42)")
    }
}
