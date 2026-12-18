import Foundation
import Testing
import VelaCore
@testable import VelaSigning

@Suite("SigningDecisionEngine · JITLess & TN3125/TN2415 Invariants")
struct SigningDecisionEngineTests {
    private let engine = SigningDecisionEngine()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Importing or changing a P12 identity NEVER alters installed host or extension entitlement verdicts")
    func importingP12NeverChangesInstalledEntitlementAudit() throws {
        let hostMachO = try SigningTestFixtures.makeSignedMachO64(
            identifier: "app.vela.host",
            teamID: "TEAM123456",
            entitlementsDict: [
                "application-identifier": "TEAM123456.app.vela.host",
                "com.apple.developer.team-identifier": "TEAM123456",
                "get-task-allow": false,
                "com.apple.security.application-groups": ["group.vela.shared"],
            ]
        )
        let hostSigned = try MachOEntitlementReader.read(from: hostMachO)
        let hostSnap = TargetLayerSnapshot(
            targetName: "Vela",
            isInstalled: true,
            signedExecutable: hostSigned
        )
        let extSnap = TargetLayerSnapshot(targetName: "VelaLiveProcess", isInstalled: false)

        let beforeImport = engine.assess(
            outcome: .runInVela,
            context: SigningAssessmentContext(
                appName: "Reader",
                targetBundleID: "com.example.reader",
                hostSnapshot: hostSnap,
                extensionSnapshot: extSnap,
                importedIdentity: nil,
                knownHostTeamID: "TEAM123456",
                referenceDate: now
            )
        )

        let afterImport = engine.assess(
            outcome: .runInVela,
            context: SigningAssessmentContext(
                appName: "Reader",
                targetBundleID: "com.example.reader",
                hostSnapshot: hostSnap,
                extensionSnapshot: extSnap,
                importedIdentity: SigningTestFixtures.makeIdentity(fingerprint: "NEW_P12", teamID: "TEAM123456"),
                knownHostTeamID: "TEAM123456",
                referenceDate: now
            )
        )

        #expect(beforeImport.hostAudit == afterImport.hostAudit)
        #expect(beforeImport.extensionAudit == afterImport.extensionAudit)
        #expect(afterImport.hostAudit?.getTaskAllow == false)
        #expect(afterImport.blockers.contains { $0.failedCheck == "host_get_task_allow" })
        #expect(afterImport.blockers.contains { $0.plainLanguageReason.contains("Importing a key won't change the installed app") })
    }

    @Test("Missing VelaLiveProcess or missing get-task-allow NEVER blocks Sign & Export")
    func missingExtensionAndGetTaskAllowNeverBlockSignAndExport() throws {
        let hostMachO = try SigningTestFixtures.makeSignedMachO64(
            identifier: "app.vela.host",
            teamID: "TEAM123456",
            entitlementsDict: ["get-task-allow": false]
        )
        let hostSnap = TargetLayerSnapshot(
            targetName: "Vela",
            isInstalled: true,
            signedExecutable: try MachOEntitlementReader.read(from: hostMachO)
        )
        let missingExtSnap = TargetLayerSnapshot(targetName: "VelaLiveProcess", isInstalled: false)
        let profile = try ProvisioningProfileReader.parse(
            profileData: try SigningTestFixtures.makeMobileProvision(
                bundleIDPattern: "com.example.reader",
                getTaskAllow: false,
                provisionedDevices: ["UDID-1"],
                expirationDate: now.addingTimeInterval(86_400 * 30)
            )
        )

        let exportReport = engine.assess(
            outcome: .signAndExport,
            context: SigningAssessmentContext(
                appName: "Reader",
                targetBundleID: "com.example.reader",
                hostSnapshot: hostSnap,
                extensionSnapshot: missingExtSnap,
                targetProfile: profile,
                importedIdentity: SigningTestFixtures.makeIdentity(notAfter: now.addingTimeInterval(86_400 * 300)),
                referenceDate: now
            )
        )

        #expect(exportReport.readiness == .ready)
        #expect(exportReport.blockers.isEmpty)
        #expect(exportReport.slotCost == 0)
        #expect(exportReport.appIDCost == 0)
    }

    @Test("Overprivileged VelaLiveProcess with host-only Keychain group, disjoint App Groups, and distinct App ID prefix are flagged independently")
    func detectsOverprivilegedExtensionDisjointGroupsAndPrefixMismatch() throws {
        let hostMachO = try SigningTestFixtures.makeSignedMachO64(
            identifier: "app.vela.host",
            teamID: "TEAM123456",
            entitlementsDict: [
                "application-identifier": "LEGACY0001.app.vela.host",
                "com.apple.developer.team-identifier": "TEAM123456",
                "get-task-allow": true,
                "com.apple.security.application-groups": ["group.vela.alpha"],
                "keychain-access-groups": ["TEAM123456.app.vela.host-only", "TEAM123456.app.vela.shared"],
            ]
        )
        let extMachO = try SigningTestFixtures.makeSignedMachO64(
            identifier: "app.vela.host.liveprocess",
            teamID: "TEAM123456",
            entitlementsDict: [
                "application-identifier": "TEAM123456.app.vela.host.liveprocess",
                "com.apple.developer.team-identifier": "TEAM123456",
                "get-task-allow": true,
                "com.apple.security.application-groups": ["group.vela.beta"],
                // Overprivileged: extension received host-only Keychain group!
                "keychain-access-groups": ["TEAM123456.app.vela.host-only", "TEAM123456.app.vela.shared"],
            ]
        )

        let hostSnap = TargetLayerSnapshot(
            targetName: "Vela",
            isInstalled: true,
            signedExecutable: try MachOEntitlementReader.read(from: hostMachO),
            hostOnlyKeychainGroupIdentifier: "TEAM123456.app.vela.host-only"
        )
        let extSnap = TargetLayerSnapshot(
            targetName: "VelaLiveProcess",
            isInstalled: true,
            signedExecutable: try MachOEntitlementReader.read(from: extMachO),
            hostOnlyKeychainGroupIdentifier: "TEAM123456.app.vela.host-only"
        )

        let report = engine.assess(
            outcome: .runInVela,
            context: SigningAssessmentContext(
                appName: "Reader",
                targetBundleID: "com.example.reader",
                hostSnapshot: hostSnap,
                extensionSnapshot: extSnap,
                importedIdentity: SigningTestFixtures.makeIdentity(notAfter: now.addingTimeInterval(86_400 * 300)),
                referenceDate: now
            )
        )

        #expect(report.readiness == .blocked)
        #expect(report.hostAudit?.appIDPrefixMatchesTeamID == false)
        #expect(report.extensionAudit?.hasHostOnlyKeychainGroup == true)
        #expect(report.extensionAudit?.sharedAppGroupsIntersection.isEmpty == true)
        #expect(report.blockers.contains { $0.failedCheck == "extension_overprivileged_keychain" })
        #expect(report.blockers.contains { $0.failedCheck == "disjoint_app_groups" })
        #expect(report.blockers.contains { $0.failedCheck == "app_id_prefix_team_mismatch" })
    }

    @Test("Active certificate with expired profile recommends profile renewal ONLY (never revoking cert or buying JIT cert)")
    func activeCertExpiredProfileAndOfflineTrustAndNoJITCertAdvice() throws {
        let expiredProfile = try ProvisioningProfileReader.parse(
            profileData: try SigningTestFixtures.makeMobileProvision(
                expirationDate: now.addingTimeInterval(-3600)
            )
        )
        let validIdentity = SigningTestFixtures.makeIdentity(
            trustStatus: .valid,
            notAfter: now.addingTimeInterval(86_400 * 300)
        )

        let expiredProfileReport = engine.assess(
            outcome: .signAndExport,
            context: SigningAssessmentContext(
                appName: "Reader",
                targetBundleID: "com.example.reader",
                targetProfile: expiredProfile,
                importedIdentity: validIdentity,
                referenceDate: now
            )
        )

        #expect(expiredProfileReport.blockers.contains { $0.failedCheck == "profile_expired" })
        for blocker in expiredProfileReport.blockers {
            let combined = (blocker.plainLanguageReason + " " + blocker.correctiveAction).lowercased()
            #expect(!combined.contains("revoke your certificate"))
            #expect(!combined.contains("buy a jit"))
            #expect(!combined.contains("jit certificate"))
        }

        // Offline trust -> actionRequired (NOT revoked!)
        let offlineIdentity = SigningTestFixtures.makeIdentity(
            trustStatus: .inconclusiveOffline,
            notAfter: now.addingTimeInterval(86_400 * 300)
        )
        let offlineReport = engine.assess(
            outcome: .signAndExport,
            context: SigningAssessmentContext(
                appName: "Reader",
                targetBundleID: "com.example.reader",
                importedIdentity: offlineIdentity,
                referenceDate: now
            )
        )
        #expect(offlineReport.readiness == .actionRequired)
        #expect(offlineReport.blockers.contains { $0.failedCheck == "trust_check_offline" })
        #expect(!offlineReport.blockers.contains { $0.failedCheck == "certificate_revoked" })
    }

    @Test("FairPlay encryption, macOS-only entitlements, and test-library vs guest-launch separation are enforced")
    func fairPlayMacOSEntitlementsAndSeparateLaunchEvidence() {
        let report = engine.assess(
            outcome: .runInVela,
            context: SigningAssessmentContext(
                appName: "Reader",
                targetBundleID: "com.example.reader",
                isFairPlayEncrypted: true,
                targetRequestedEntitlements: EntitlementSet(values: [
                    "com.apple.security.cs.allow-jit": .bool(true),
                ]),
                importedIdentity: SigningTestFixtures.makeIdentity(notAfter: now.addingTimeInterval(86_400 * 300)),
                testLibraryPassed: true,
                guestLaunchVerified: false,
                jitRequirement: .required,
                referenceDate: now
            )
        )

        #expect(report.readiness == .blocked)
        #expect(report.blockers.contains { $0.failedCheck == "fairplay_encryption" })
        #expect(report.blockers.contains { $0.failedCheck == "unsupported_macos_entitlement" })
        #expect(report.blockers.contains { $0.failedCheck == "jit_required" })
        #expect(report.evidence.contains { $0.key == "test_library_validation" && $0.status == .verified })
        #expect(report.evidence.contains { $0.key == "guest_launch" && $0.status == .failed })
    }

    @Test("Fallback host-only Keychain audit detects .host leaks in VelaLiveProcess and allows clean .shared groups")
    func fallbackHostKeychainSuffixDetectsDotHostLeakInLiveProcess() throws {
        let hostMachO = try SigningTestFixtures.makeSignedMachO64(
            identifier: "app.vela.ios",
            teamID: "TEAM123456",
            entitlementsDict: [
                "application-identifier": "TEAM123456.app.vela.ios",
                "com.apple.developer.team-identifier": "TEAM123456",
                "get-task-allow": true,
                "com.apple.security.application-groups": ["group.app.vela.ios"],
                "keychain-access-groups": ["TEAM123456.app.vela.ios.host", "TEAM123456.app.vela.ios.shared"],
            ]
        )
        let leakedExtMachO = try SigningTestFixtures.makeSignedMachO64(
            identifier: "app.vela.ios.liveprocess",
            teamID: "TEAM123456",
            entitlementsDict: [
                "application-identifier": "TEAM123456.app.vela.ios.liveprocess",
                "com.apple.developer.team-identifier": "TEAM123456",
                "get-task-allow": true,
                "com.apple.security.application-groups": ["group.app.vela.ios"],
                "keychain-access-groups": ["TEAM123456.app.vela.ios.host", "TEAM123456.app.vela.ios.shared"],
            ]
        )
        let cleanExtMachO = try SigningTestFixtures.makeSignedMachO64(
            identifier: "app.vela.ios.liveprocess",
            teamID: "TEAM123456",
            entitlementsDict: [
                "application-identifier": "TEAM123456.app.vela.ios.liveprocess",
                "com.apple.developer.team-identifier": "TEAM123456",
                "get-task-allow": true,
                "com.apple.security.application-groups": ["group.app.vela.ios"],
                "keychain-access-groups": ["TEAM123456.app.vela.ios.shared", "TEAM123456.app.vela.ios.shared.1"],
            ]
        )

        let hostSnap = TargetLayerSnapshot(
            targetName: "Vela",
            isInstalled: true,
            signedExecutable: try MachOEntitlementReader.read(from: hostMachO)
        )
        let leakedReport = engine.assess(
            outcome: .runInVela,
            context: SigningAssessmentContext(
                appName: "Reader",
                targetBundleID: "com.example.reader",
                hostSnapshot: hostSnap,
                extensionSnapshot: TargetLayerSnapshot(
                    targetName: "VelaLiveProcess",
                    isInstalled: true,
                    signedExecutable: try MachOEntitlementReader.read(from: leakedExtMachO)
                ),
                importedIdentity: SigningTestFixtures.makeIdentity(notAfter: now.addingTimeInterval(86_400 * 300)),
                referenceDate: now
            )
        )
        #expect(leakedReport.hostAudit?.hasHostOnlyKeychainGroup == true)
        #expect(leakedReport.extensionAudit?.hasHostOnlyKeychainGroup == true)
        #expect(leakedReport.blockers.contains { $0.failedCheck == "extension_overprivileged_keychain" })

        let cleanReport = engine.assess(
            outcome: .runInVela,
            context: SigningAssessmentContext(
                appName: "Reader",
                targetBundleID: "com.example.reader",
                hostSnapshot: hostSnap,
                extensionSnapshot: TargetLayerSnapshot(
                    targetName: "VelaLiveProcess",
                    isInstalled: true,
                    signedExecutable: try MachOEntitlementReader.read(from: cleanExtMachO)
                ),
                importedIdentity: SigningTestFixtures.makeIdentity(notAfter: now.addingTimeInterval(86_400 * 300)),
                referenceDate: now
            )
        )
        #expect(cleanReport.hostAudit?.hasHostOnlyKeychainGroup == true)
        #expect(cleanReport.extensionAudit?.hasHostOnlyKeychainGroup == false)
        #expect(!cleanReport.blockers.contains { $0.failedCheck == "extension_overprivileged_keychain" })
    }
}
