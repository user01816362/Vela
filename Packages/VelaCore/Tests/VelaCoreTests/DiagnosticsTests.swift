import Foundation
import Testing
@testable import VelaCore

@Suite("Diagnostics: SystemHealthGuard & P7 Redacted Support Reports")
struct DiagnosticsTests {
    @Test("SystemHealthGuard checks disk headroom and detects persisted crash loops without signal handlers")
    func systemHealthDiskAndCrashLoopSentinel() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-health-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let store = AtomicFileStore(rootDirectory: root)
        let guardActor = SystemHealthGuard(
            store: store,
            thresholds: SystemHealthThresholds(
                minimumDiskHeadroomBytes: 100_000_000,
                crashLoopWindowSeconds: 120,
                crashLoopAbortThreshold: 3
            ),
            diskCapacityProvider: { _ in 50_000_000 }
        )

        await #expect(throws: VelaError.self) {
            try await guardActor.checkDiskCapacity(requiredBytes: 10_000_000, at: root)
        }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        // Simulate 3 unclean restarts within window
        #expect(await guardActor.recordSessionStart(at: t0) == false)
        #expect(await guardActor.recordSessionStart(at: t0.addingTimeInterval(15)) == false)
        #expect(await guardActor.recordSessionStart(at: t0.addingTimeInterval(30)) == false)
        let triggered = await guardActor.recordSessionStart(at: t0.addingTimeInterval(45))
        #expect(triggered)

        // Reload on fresh actor to verify persisted sentinel survived crash
        let reloaded = SystemHealthGuard(
            store: store,
            thresholds: SystemHealthThresholds(crashLoopWindowSeconds: 120, crashLoopAbortThreshold: 3),
            diskCapacityProvider: { _ in 500_000_000 }
        )
        await reloaded.loadPersistedSentinel()
        #expect(await reloaded.isCrashLoopDetected(at: t0.addingTimeInterval(50)))

        await reloaded.resetCrashLoopSentinel()
        #expect(await reloaded.isCrashLoopDetected(at: t0.addingTimeInterval(55)) == false)

        let snap = await reloaded.captureSnapshot(for: root, at: t0.addingTimeInterval(60))
        #expect(snap.availableDiskBytes == 500_000_000)
        #expect(!snap.isCrashLoopDetected)
    }

    @Test("P7: Three-state Developer Mode NEVER advises turning it on when status is unknown")
    func p7DeveloperModeThreeStateGuidance() {
        #expect(DeveloperModeStatus.disabled.guidanceMessage != nil)
        #expect(DeveloperModeStatus.enabled.guidanceMessage == nil)
        #expect(DeveloperModeStatus.unknown.guidanceMessage == nil)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let unknownReport = SupportReportBuilder.build(
            from: SupportReportInput(
                stage: "install",
                route: "direct",
                osBuild: "27A100",
                appVersion: "1.0",
                eventDate: now.addingTimeInterval(-12),
                referenceDate: now,
                errorCategory: .entitlementMismatch,
                developerMode: .unknown,
                technicalCode: "INSTALL_BLOCKED"
            ),
            for: .supportExport
        )
        #expect(unknownReport.developerMode == .unknown)
        #expect(unknownReport.developerModeGuidance == nil)
        #expect(!unknownReport.formattedPreviewText().contains("Turn on Developer Mode"))
    }

    @Test("P7: Fake secrets in notes and nested errors are scrubbed across all four destinations")
    func p7RedactsSecretsAcrossAllFourDestinations() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fakeEmail = "alice.dev@example.com"
        let fakePath = "/Users/alice/Library/Application Support/Vela/secret.p12"
        let fakeJWT = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        let fakeAPIKey = "sk-secretkey1234567890abcd"
        let fakeUDID = "00008130-001A2B3C4D5E6F78"
        let fakeTeamID = "AB12CD34EF"
        let fakeQuery = "access_token=topsecret999&user=alice"
        let fakePEM = "-----BEGIN PRIVATE KEY-----\nMIIEvAIBADANBgkqhkiG9w0\n-----END PRIVATE KEY-----"
        let fakePairing = "HostPrivateKey=supersecretpairingmaterial"

        let input = SupportReportInput(
            stage: "signing",
            route: "sign_and_export",
            osBuild: "27A200",
            appVersion: "1.0 (12)",
            eventDate: now.addingTimeInterval(-30),
            referenceDate: now,
            errorCategory: .credentialInvalid,
            developerMode: .unknown,
            technicalCode: "SIGN_FAILED",
            rawDiagnosticNotes: "Account \(fakeEmail) at \(fakePath) Bearer \(fakeJWT) \(fakeAPIKey) TeamID=\(fakeTeamID)",
            nestedErrorDescriptions: [
                "Device \(fakeUDID) failed https://api.example.com/v1/cert?\(fakeQuery)",
                "\(fakePairing) \(fakePEM)",
            ]
        )

        let forbiddenLeaks = [
            fakeEmail,
            "/Users/alice",
            fakeJWT,
            fakeAPIKey,
            fakeUDID,
            fakeTeamID,
            "topsecret999",
            "MIIEvAIBADANBgkqhkiG9w0",
            "supersecretpairingmaterial",
        ]

        // Independently verify all four report destinations per P7
        for destination in ReportDestination.allCases {
            let report = SupportReportBuilder.build(from: input, for: destination)
            let preview = report.formattedPreviewText()
            #expect(report.relativeTimestampSeconds == -30)
            #expect(report.stage == "signing")
            #expect(report.errorCategory == .credentialInvalid)
            for leak in forbiddenLeaks {
                #expect(!preview.contains(leak), "Destination \(destination.rawValue) leaked \(leak)")
                #expect(!report.sanitizedNotes.contains(leak))
                for nested in report.sanitizedNestedErrors {
                    #expect(!nested.contains(leak))
                }
            }
        }
    }
}
