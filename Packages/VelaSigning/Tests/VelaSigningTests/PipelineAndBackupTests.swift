import CryptoKit
import Foundation
import Testing
import VelaCore
@testable import VelaSigning

@Suite("RefreshScheduler & IPASignaturePipeline (P6)")
struct PipelineAndRefreshTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("RefreshScheduler orders by earliest effective expiry, places Vela LAST, maps profiles explicitly, and retries only failures")
    func refreshSchedulerOrderingSelfRefreshAndRetryFailedOnly() throws {
        let scheduler = RefreshScheduler()
        let vela = SigningTestFixtures.makeAppRecord(bundleID: "app.vela.host", name: "Vela", isHostApp: true)
        let notes = SigningTestFixtures.makeAppRecord(bundleID: "com.example.notes", name: "Notes")
        let reader = SigningTestFixtures.makeAppRecord(bundleID: "com.example.reader", name: "Reader")
        let runningApp = SigningTestFixtures.makeAppRecord(bundleID: "com.example.open", name: "OpenApp")
        let foreignApp = SigningTestFixtures.makeAppRecord(bundleID: "com.foreign.app", name: "Foreign")

        let plan = scheduler.buildPlan(candidates: [
            // Vela has earliest expiry, yet MUST still be placed LAST!
            RefreshCandidate(
                appRecord: vela,
                certificateExpiry: now.addingTimeInterval(86_400 * 10),
                profileExpiry: now.addingTimeInterval(3_600),
                isManagedByVela: true,
                hasVerifiedSelfRefreshRoute: true
            ),
            RefreshCandidate(
                appRecord: notes,
                certificateExpiry: now.addingTimeInterval(86_400 * 30),
                profileExpiry: now.addingTimeInterval(86_400 * 5),
                isManagedByVela: true,
                runningState: .unknown // Unknown is NOT confirmedRunning -> stays eligible!
            ),
            RefreshCandidate(
                appRecord: reader,
                certificateExpiry: now.addingTimeInterval(86_400 * 2),
                profileExpiry: now.addingTimeInterval(86_400 * 6),
                isManagedByVela: true
            ),
            RefreshCandidate(appRecord: runningApp, isManagedByVela: true, runningState: .confirmedRunning),
            RefreshCandidate(appRecord: foreignApp, isManagedByVela: false),
        ])

        #expect(plan.orderedExecutionQueue.map(\.displayName) == ["Reader", "Notes", "Vela"])
        #expect(plan.hostSelfRefreshEntry?.selfRefreshNotice == "Vela may close. Reopen to check renewal.")
        #expect(plan.skippedApps.contains { $0.initialState == .skippedRunning && $0.displayName == "OpenApp" })
        #expect(plan.skippedApps.contains { $0.initialState == .skippedForeign && $0.displayName == "Foreign" })

        // Explicit target profile mapping works regardless of shuffled order and throws if extension profile missing
        let extProfile = try ProvisioningProfileReader.parse(
            profileData: try SigningTestFixtures.makeMobileProvision(bundleIDPattern: "com.example.reader.widget")
        )
        let mainProfile = try ProvisioningProfileReader.parse(
            profileData: try SigningTestFixtures.makeMobileProvision(bundleIDPattern: "com.example.reader")
        )
        let mapped = try scheduler.mapTargetProfiles(
            mainBundleID: "com.example.reader",
            extensionBundleIDs: ["com.example.reader.widget"],
            providedProfiles: [extProfile, mainProfile]
        )
        #expect(mapped["com.example.reader"] == mainProfile)
        #expect(mapped["com.example.reader.widget"] == extProfile)

        #expect(throws: VelaError.self) {
            _ = try scheduler.mapTargetProfiles(
                mainBundleID: "com.example.reader",
                extensionBundleIDs: ["com.example.reader.missing"],
                providedProfiles: [mainProfile]
            )
        }

        // Queued/sent receipt NEVER becomes verified without device expiry improvement
        #expect(scheduler.reconcileOutcome(priorExpiry: now, observedExpiry: now.addingTimeInterval(86_400), wasSent: false, deviceConfirmed: false) == .queued)
        #expect(scheduler.reconcileOutcome(priorExpiry: now, observedExpiry: now, wasSent: true, deviceConfirmed: true) == .unconfirmed)
        #expect(scheduler.reconcileOutcome(priorExpiry: now, observedExpiry: now.addingTimeInterval(86_400), wasSent: true, deviceConfirmed: true) == .verified)

        // Retry failed only preserves verified successes
        let batch = scheduler.buildBatchResult(results: [
            RefreshItemResult(appID: notes.id, bundleIdentifier: notes.bundleIdentifier, displayName: "Notes", state: .verified),
            RefreshItemResult(appID: runningApp.id, bundleIdentifier: runningApp.bundleIdentifier, displayName: "OpenApp", state: .skippedRunning),
            RefreshItemResult(appID: reader.id, bundleIdentifier: reader.bundleIdentifier, displayName: "Reader", state: .failed, errorSummary: "Offline"),
        ])
        #expect(batch.summaryLine == "1 renewed · 1 open · 1 needs attention")
        let retries = scheduler.retryFailedOnly(from: batch)
        #expect(retries.map(\.displayName) == ["Reader"])

        // Simultaneous expiry reminder grouping
        let group = scheduler.nextExpiryReminderGroup(
            candidates: [
                RefreshCandidate(appRecord: notes, profileExpiry: now.addingTimeInterval(86_400 * 2)),
                RefreshCandidate(appRecord: reader, profileExpiry: now.addingTimeInterval(86_400 * 2 + 600)),
            ],
            leadTimeSeconds: 86_400,
            now: now
        )
        #expect(group?.affectedAppNames == ["Notes", "Reader"])
    }

    @Test("IPASignaturePipeline preserves original IPA, signs inside-out, reuses/invalidates cache, and blocks P6 plan drift")
    func signingPipelineStagingCacheInvalidationAndP6Drift() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-pipe-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let sourceURL = root.appendingPathComponent("OriginalReader.ipa")
        let originalBytes = Data("ORIGINAL-IPA-BYTES-DO-NOT-MUTATE".utf8)
        try originalBytes.write(to: sourceURL)
        let originalDigest = try ArchiveSafetyValidator.streamingSHA256(of: sourceURL)

        let signer = MockTargetCodeSigner()
        let pipeline = IPASignaturePipeline(workspaceRoot: root.appendingPathComponent("Work"), targetSigner: signer)

        let identity = SigningTestFixtures.makeIdentity(
            fingerprint: "FP_SIGN_1",
            teamID: "TEAM_A",
            notAfter: now.addingTimeInterval(86_400 * 300)
        )
        let mainProfile = try ProvisioningProfileReader.parse(
            profileData: try SigningTestFixtures.makeMobileProvision(
                bundleIDPattern: "com.example.reader",
                expirationDate: now.addingTimeInterval(86_400 * 7)
            )
        )
        let widgetProfile = try ProvisioningProfileReader.parse(
            profileData: try SigningTestFixtures.makeMobileProvision(
                bundleIDPattern: "com.example.reader.widget",
                expirationDate: now.addingTimeInterval(86_400 * 7)
            )
        )

        let targets = [
            SigningTargetDescriptor(
                relativePath: "Payload/Reader.app",
                originalBundleID: "com.example.reader",
                mappedBundleID: "com.example.reader",
                depth: 0,
                isMainApp: true,
                contentDigestSHA256: "main-digest-v1"
            ),
            SigningTargetDescriptor(
                relativePath: "Payload/Reader.app/PlugIns/Widget.appex",
                originalBundleID: "com.example.reader.widget",
                mappedBundleID: "com.example.reader.widget",
                depth: 2,
                isMainApp: false,
                contentDigestSHA256: "widget-digest-v1"
            ),
        ]

        let request = SigningPipelineRequest(
            sourceIPAURL: sourceURL,
            appName: "Reader",
            mainBundleID: "com.example.reader",
            nestedTargets: targets,
            identity: identity,
            profilesByTarget: [
                "com.example.reader": mainProfile,
                "com.example.reader.widget": widgetProfile,
            ],
            currentOSBuild: "27A100",
            now: now
        )

        // First run signs inside-out (widget first, main app last) and leaves original untouched
        let first = try await pipeline.execute(request)
        #expect(!first.reusedCachedArtifact)
        #expect(first.signedTargetsInOrder == ["com.example.reader.widget", "com.example.reader"])
        #expect(try Data(contentsOf: sourceURL) == originalBytes)
        #expect(first.originalUntouchedDigest == originalDigest)
        #expect(await signer.count() == 2)

        // Identical repeat reuses verified cached artifact (0 additional signer calls)
        let second = try await pipeline.execute(request)
        #expect(second.reusedCachedArtifact)
        #expect(await signer.count() == 2)

        // Changing nested framework/extension digest invalidates cache!
        let modifiedNestedTargets = [
            targets[0],
            SigningTargetDescriptor(
                relativePath: targets[1].relativePath,
                originalBundleID: targets[1].originalBundleID,
                mappedBundleID: targets[1].mappedBundleID,
                depth: targets[1].depth,
                isMainApp: false,
                contentDigestSHA256: "widget-digest-v2-CHANGED"
            ),
        ]
        let thirdRequest = SigningPipelineRequest(
            sourceIPAURL: sourceURL,
            appName: "Reader",
            mainBundleID: "com.example.reader",
            nestedTargets: modifiedNestedTargets,
            identity: identity,
            profilesByTarget: request.profilesByTarget,
            currentOSBuild: "27A100",
            now: now
        )
        let third = try await pipeline.execute(thirdRequest)
        #expect(!third.reusedCachedArtifact)
        #expect(await signer.count() == 4)

        // P6: Changing team between review and commit MUST fail with PLAN_TEAM_DRIFT
        let approvedPlan = SigningPlanSnapshot(
            artifactDigest: originalDigest,
            targetBundleIDs: ["com.example.reader", "com.example.reader.widget"],
            signerFingerprint: identity.fingerprintSHA256,
            teamID: "TEAM_A",
            profileDigestsByTarget: [
                "com.example.reader": mainProfile.profileDigestSHA256,
                "com.example.reader.widget": widgetProfile.profileDigestSHA256,
            ]
        )
        let driftedIdentity = SigningTestFixtures.makeIdentity(
            fingerprint: "FP_SIGN_2",
            teamID: "TEAM_B",
            notAfter: now.addingTimeInterval(86_400 * 300)
        )
        let driftedRequest = SigningPipelineRequest(
            sourceIPAURL: sourceURL,
            appName: "Reader",
            mainBundleID: "com.example.reader",
            nestedTargets: targets,
            identity: driftedIdentity,
            profilesByTarget: request.profilesByTarget,
            approvedPlan: approvedPlan,
            currentOSBuild: "27A100",
            now: now
        )
        do {
            _ = try await pipeline.execute(driftedRequest)
            Issue.record("Expected P6 team drift failure")
        } catch let error as VelaError {
            #expect(error.technicalCode == "PLAN_TEAM_DRIFT")
            #expect(error.correctiveAction == "Review Again")
        }
    }

    @Test("IPASignaturePipeline cache hit returns mapped bundle IDs and cleans up Staging/<UUID> directories")
    func signingPipelineCachedMappedBundleIDsAndStagingCleanup() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-pipe-map-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let sourceURL = root.appendingPathComponent("Reader.ipa")
        try Data("MAP-TEST-IPA".utf8).write(to: sourceURL)
        let workDir = root.appendingPathComponent("Work")
        let signer = MockTargetCodeSigner()
        let pipeline = IPASignaturePipeline(workspaceRoot: workDir, targetSigner: signer)

        let identity = SigningTestFixtures.makeIdentity(
            fingerprint: "FP_MAP_1",
            teamID: "TEAM_A",
            notAfter: now.addingTimeInterval(86_400 * 300)
        )
        let customMainID = "com.custom.reader"
        let mainProfile = try ProvisioningProfileReader.parse(
            profileData: try SigningTestFixtures.makeMobileProvision(
                bundleIDPattern: customMainID,
                expirationDate: now.addingTimeInterval(86_400 * 7)
            )
        )
        let widgetProfile = try ProvisioningProfileReader.parse(
            profileData: try SigningTestFixtures.makeMobileProvision(
                bundleIDPattern: "com.example.reader.widget",
                expirationDate: now.addingTimeInterval(86_400 * 7)
            )
        )
        let targets = [
            SigningTargetDescriptor(
                relativePath: "Payload/Reader.app",
                originalBundleID: "com.example.reader",
                mappedBundleID: "com.example.reader",
                depth: 0,
                isMainApp: true,
                contentDigestSHA256: "m1"
            ),
            SigningTargetDescriptor(
                relativePath: "Payload/Reader.app/PlugIns/Widget.appex",
                originalBundleID: "com.example.reader.widget",
                mappedBundleID: "com.example.reader.widget",
                depth: 2,
                isMainApp: false,
                contentDigestSHA256: "w1"
            ),
        ]
        let req = SigningPipelineRequest(
            sourceIPAURL: sourceURL,
            appName: "Reader",
            mainBundleID: "com.example.reader",
            nestedTargets: targets,
            customizationOptions: IPACustomizationOptions(customBundleIdentifier: customMainID),
            identity: identity,
            profilesByTarget: [
                customMainID: mainProfile,
                "com.example.reader.widget": widgetProfile,
            ],
            currentOSBuild: "27A100",
            now: now
        )

        let fresh = try await pipeline.execute(req)
        #expect(!fresh.reusedCachedArtifact)
        #expect(fresh.signedTargetsInOrder == ["com.example.reader.widget", customMainID])

        let cached = try await pipeline.execute(req)
        #expect(cached.reusedCachedArtifact)
        #expect(cached.signedTargetsInOrder == ["com.example.reader.widget", customMainID])
        #expect(await signer.count() == 2)

        // Verify no Staging/<UUID> directories leaked after signing
        let stagingDir = workDir.appendingPathComponent("Staging")
        let remaining = (try? fm.contentsOfDirectory(atPath: stagingDir.path)) ?? []
        #expect(remaining.isEmpty)
    }
}
