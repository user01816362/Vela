import Foundation
import Security
import Testing
import VelaCore
@testable import VelaSigning

@Suite("Identity Parsers, Entitlement Reader, and PKCS12 Keychain Store")
struct IdentityAndEntitlementTests {
    @Test("X509CertificateParser parses synthetic DER cert including non-zero startIndex slices")
    func x509CertificateParserExtractsSubjectTeamAndValidity() throws {
        let der = SigningTestFixtures.makeSyntheticX509DER(
            commonName: "Apple Development: Vela",
            teamOU: "ABC1234567",
            organization: "Vela Labs",
            notBeforeUTC: "260101000000Z",
            notAfterUTC: "280101000000Z"
        )
        var padded = Data([0xFF, 0xFE, 0xFD, 0xFC, 0xFB])
        padded.append(der)
        let slice = padded[5..<(5 + der.count)]

        let info = try X509CertificateParser.parse(derData: slice)
        #expect(info.commonName == "Apple Development: Vela")
        #expect(info.organizationalUnit == "ABC1234567")
        #expect(info.organization == "Vela Labs")
        #expect(info.sha256Fingerprint.count == 64)
        #expect(info.notBefore != nil)
        #expect(info.notAfter != nil)

        #expect(throws: VelaError.self) {
            _ = try X509CertificateParser.parse(derData: Data([0x01, 0x02, 0x03]))
        }
    }

    @Test("MachOEntitlementReader extracts CodeDirectory, Entitlements XML, and leaf cert fingerprint")
    func machOEntitlementReaderParsesSuperBlob() throws {
        let certDER = SigningTestFixtures.makeSyntheticX509DER(teamOU: "TEAM999888")
        let expectedFP = X509CertificateParser.sha256Hex(certDER)

        let machO = try SigningTestFixtures.makeSignedMachO64(
            identifier: "app.vela.host",
            teamID: "TEAM999888",
            entitlementsDict: [
                "application-identifier": "TEAM999888.app.vela.host",
                "com.apple.developer.team-identifier": "TEAM999888",
                "get-task-allow": true,
                "com.apple.security.application-groups": ["group.app.vela.shared"],
                "keychain-access-groups": ["TEAM999888.app.vela.host-only", "TEAM999888.app.vela.shared"],
            ],
            leafCertDER: certDER
        )

        // Verify non-zero startIndex slice handling
        let padded = Data(repeating: 0xEE, count: 11) + machO
        let slice = padded[11..<(11 + machO.count)]

        let evidence = try MachOEntitlementReader.read(from: slice)
        #expect(evidence.hasEmbeddedSignature)
        #expect(evidence.codeDirectoryIdentifier == "app.vela.host")
        #expect(evidence.codeDirectoryTeamID == "TEAM999888")
        #expect(evidence.entitlements.getTaskAllow == true)
        #expect(evidence.entitlements.appGroups == ["group.app.vela.shared"])
        #expect(evidence.leafCertificateFingerprint == expectedFP)
        #expect(evidence.leafCertificateTeamOU == "TEAM999888")
    }

    @Test("ProvisioningProfileReader classifies development, adHoc, enterprise, and AppStore profiles")
    func provisioningProfileClassificationAndPrefixSeparation() throws {
        let certDER = SigningTestFixtures.makeSyntheticX509DER(teamOU: "TEAM111222")
        let certFP = X509CertificateParser.sha256Hex(certDER)

        let devData = try SigningTestFixtures.makeMobileProvision(
            teamID: "TEAM111222",
            appIDPrefix: "LEGACY9999",
            bundleIDPattern: "com.example.*",
            getTaskAllow: true,
            provisionedDevices: ["00008130-0011223344556677"],
            developerCertDERs: [certDER]
        )
        let devProfile = try ProvisioningProfileReader.parse(profileData: devData)
        #expect(devProfile.kind == .development)
        #expect(devProfile.primaryTeamID == "TEAM111222")
        #expect(devProfile.primaryAppIDPrefix == "LEGACY9999")
        #expect(devProfile.authorizesBundleIdentifier("com.example.reader"))
        #expect(!devProfile.authorizesBundleIdentifier("com.other.app"))
        #expect(devProfile.authorizesCertificate(fingerprintSHA256: certFP))
        #expect(devProfile.authorizesDevice(udid: "00008130-0011223344556677"))

        let adHocProfile = try ProvisioningProfileReader.parse(
            profileData: try SigningTestFixtures.makeMobileProvision(
                getTaskAllow: false,
                provisionedDevices: ["UDID-1"]
            )
        )
        #expect(adHocProfile.kind == .adHoc)

        let enterpriseProfile = try ProvisioningProfileReader.parse(
            profileData: try SigningTestFixtures.makeMobileProvision(
                getTaskAllow: false,
                provisionedDevices: [],
                provisionsAllDevices: true
            )
        )
        #expect(enterpriseProfile.kind == .enterprise)

        let appStoreProfile = try ProvisioningProfileReader.parse(
            profileData: try SigningTestFixtures.makeMobileProvision(
                getTaskAllow: false,
                provisionedDevices: [],
                provisionsAllDevices: false
            )
        )
        #expect(appStoreProfile.kind == .appStore)
    }

    @Test("PKCS12IdentityStore handles empty passphrase, wrong password, missing private key, wrong team, offline trust, and Keychain fail-closed")
    func pkcs12IdentityStoreLifecycleAndInvariants() async throws {
        let certDER = SigningTestFixtures.makeSyntheticX509DER(teamOU: "TEAM_ALPHA")
        let certInfo = try X509CertificateParser.parse(derData: certDER)
        let validMaterial = PKCS12ExtractedMaterial(
            leafCertificateDER: certDER,
            hasPrivateKey: true,
            certificateInfo: certInfo
        )
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. Empty passphrase "" succeeds and stores exclusively in KeychainVault (.hostOnly)
        let memory = InMemoryKeychainStorage()
        let vault = KeychainVault(storage: memory, processRole: .hostApp)
        let store = PKCS12IdentityStore(
            vault: vault,
            importer: MockPKCS12Importer(material: validMaterial, expectedPassphrase: ""),
            trustEvaluator: MockTrustEvaluator(status: .inconclusiveOffline)
        )

        let imported = try await store.importIdentity(
            p12Data: Data("mock-p12".utf8),
            passphrase: "",
            expectedHostTeamID: "TEAM_ALPHA",
            now: now
        )
        // Offline trust check MUST remain .inconclusiveOffline, NEVER .revoked!
        #expect(imported.trustStatus == .inconclusiveOffline)
        #expect(imported.hasPrivateKey)

        // Verify all stored keys use .hostOnly scope
        let storedKeys = await memory.allStoredKeys()
        #expect(!storedKeys.isEmpty)
        #expect(storedKeys.allSatisfy { $0.scope == .hostOnly })

        // 2. Wrong passphrase fails with distinct code P12_WRONG_PASSPHRASE
        do {
            _ = try await store.importIdentity(p12Data: Data("mock-p12".utf8), passphrase: "wrong", now: now)
            Issue.record("Expected wrong passphrase error")
        } catch let error as VelaError {
            #expect(error.technicalCode == "P12_WRONG_PASSPHRASE")
        }

        // 3. Wrong team fails with distinct code P12_TEAM_MISMATCH (not generic error!)
        do {
            _ = try await store.importIdentity(
                p12Data: Data("mock-p12".utf8),
                passphrase: "",
                expectedHostTeamID: "TEAM_OTHER",
                now: now
            )
            Issue.record("Expected team mismatch error")
        } catch let error as VelaError {
            #expect(error.technicalCode == "P12_TEAM_MISMATCH")
        }

        // 4. Missing private key fails with P12_MISSING_PRIVATE_KEY
        let noKeyStore = PKCS12IdentityStore(
            vault: vault,
            importer: MockPKCS12Importer(material: PKCS12ExtractedMaterial(
                leafCertificateDER: certDER,
                hasPrivateKey: false,
                certificateInfo: certInfo
            )),
            trustEvaluator: MockTrustEvaluator(status: .valid)
        )
        do {
            _ = try await noKeyStore.importIdentity(p12Data: Data("cert-only".utf8), passphrase: "", now: now)
            Issue.record("Expected missing private key error")
        } catch let error as VelaError {
            #expect(error.technicalCode == "P12_MISSING_PRIVATE_KEY")
        }

        // 5. Keychain error fails closed without mutating stored identity index
        let failingMemory = InMemoryKeychainStorage(simulatedFailureStatus: errSecInteractionNotAllowed)
        let failingStore = PKCS12IdentityStore(
            vault: KeychainVault(storage: failingMemory),
            importer: MockPKCS12Importer(material: validMaterial),
            trustEvaluator: MockTrustEvaluator(status: .valid)
        )
        await #expect(throws: VelaError.self) {
            _ = try await failingStore.importIdentity(p12Data: Data("p12".utf8), passphrase: "", now: now)
        }
        #expect(await failingStore.listIdentities().isEmpty)

        // 6. Credential replacement impact lists Vela + all affected apps
        let outgoing = SigningTestFixtures.makeIdentity(fingerprint: "FP1", teamID: "TEAM_A")
        let incoming = SigningTestFixtures.makeIdentity(fingerprint: "FP2", teamID: "TEAM_B")
        let apps = [
            SigningTestFixtures.makeAppRecord(bundleID: "app.vela.host", name: "Vela", isHostApp: true, teamID: "TEAM_A", fingerprint: "FP1"),
            SigningTestFixtures.makeAppRecord(bundleID: "com.example.reader", name: "Reader", teamID: "TEAM_A", fingerprint: "FP1"),
        ]
        let impact = await store.credentialReplacementImpact(replacing: outgoing, with: incoming, installedApps: apps)
        #expect(impact.teamChanged)
        #expect(impact.includesVelaHost)
        #expect(impact.affectedApps.count == 2)
    }
}
