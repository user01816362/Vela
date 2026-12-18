import CryptoKit
import Foundation
import Security
import Testing
import VelaCore
@testable import VelaSigning

@Suite("PureSwiftCodeSigner · ASN.1, DER Entitlements, Profile Store & End-to-End Signing")
struct PureSwiftCodeSignerTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("CoreEntitlementsDEREncoder emits canonical 0x70 / 0xB0 DER with UTF-8 sorted keys and round-trips through MachOEntitlementReader")
    func coreEntitlementsDEREncodingAndMachORoundTrip() throws {
        let entitlements: [String: Any] = [
            "z-nested": [
                "b-count": 42,
                "a-flag": false,
            ],
            "get-task-allow": true,
            "com.apple.developer.team-identifier": "TEAM123456",
            "application-identifier": "TEAM123456.app.vela.test",
            "com.apple.security.application-groups": ["group.app.vela.one", "group.app.vela.two"],
        ]

        let derData = try CoreEntitlementsDEREncoder.encode(entitlements)
        let reader = SafeDataReader(data: derData)

        let root = try #require(X509CertificateParser.readNode(in: reader, at: 0))
        #expect(root.tag == 0x70)
        #expect(root.totalLength == derData.count)

        let rootChildren = X509CertificateParser.readChildren(in: reader, container: root)
        #expect(rootChildren.count == 2)
        // Version == INTEGER 1 (0x02 0x01 0x01)
        #expect(rootChildren[0].tag == 0x02)
        #expect(reader.slice(at: rootChildren[0].contentOffset, length: rootChildren[0].contentLength) == Data([0x01]))
        // Dictionary == [CONTEXT 16] CONSTRUCTED (0xB0)
        #expect(rootChildren[1].tag == 0xB0)

        let kvNodes = X509CertificateParser.readChildren(in: reader, container: rootChildren[1])
        #expect(kvNodes.count == 5)
        var extractedKeys: [String] = []
        for pair in kvNodes {
            #expect(pair.tag == 0x30)
            let parts = X509CertificateParser.readChildren(in: reader, container: pair)
            #expect(parts.count == 2)
            #expect(parts[0].tag == 0x0C)
            let key = try #require(reader.readUTF8String(at: parts[0].contentOffset, length: parts[0].contentLength))
            extractedKeys.append(key)
        }
        #expect(extractedKeys == [
            "application-identifier",
            "com.apple.developer.team-identifier",
            "com.apple.security.application-groups",
            "get-task-allow",
            "z-nested",
        ])

        // Round-trip through MachOCodeSignatureWriter + MachOEntitlementReader
        let baseMachO = try SigningTestFixtures.makeSignedMachO64(
            identifier: "app.vela.old",
            teamID: "OLDTEAM000",
            entitlementsDict: ["application-identifier": "OLDTEAM000.app.vela.old"]
        )
        let xmlData = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        let (resignedMachO, result) = try MachOCodeSignatureWriter.signData(
            baseMachO,
            options: MachOSigningOptions(
                identifier: "app.vela.test",
                entitlementsXMLData: xmlData,
                entitlementsDERData: derData,
                credential: nil,
                signingDate: now
            )
        )

        let readBack = try MachOEntitlementReader.read(from: resignedMachO)
        #expect(readBack.hasEmbeddedSignature)
        #expect(readBack.codeDirectoryIdentifier == "app.vela.test")
        #expect(readBack.entitlements.applicationIdentifier == "TEAM123456.app.vela.test")
        #expect(readBack.entitlements.teamIdentifier == "TEAM123456")
        #expect(readBack.entitlements.getTaskAllow == true)
        #expect(readBack.entitlements.appGroups == ["group.app.vela.one", "group.app.vela.two"])
        #expect(result.evidence == readBack)
    }

    @Test("ProvisioningProfileStore persists raw CMS bytes verbatim, reloads cleanly, and prefers exact over wildcard profiles")
    func provisioningProfileStorePersistenceAndMatching() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-profiles-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let certDER = SigningTestFixtures.makeSyntheticX509DER(teamOU: "TEAM123456")
        let certSHA256 = X509CertificateParser.sha256Hex(certDER)
        let certSHA1 = Insecure.SHA1.hash(data: certDER).map { String(format: "%02X", $0) }.joined()

        let wildcardRaw = try SigningTestFixtures.makeMobileProvision(
            uuid: "AAAA-WILD-1",
            name: "Wildcard Profile",
            teamID: "TEAM123456",
            bundleIDPattern: "*",
            developerCertDERs: [certDER],
            expirationDate: now.addingTimeInterval(86_400 * 60)
        )
        let scopedRaw = try SigningTestFixtures.makeMobileProvision(
            uuid: "BBBB-SCOPED-2",
            name: "Scoped Profile",
            teamID: "TEAM123456",
            bundleIDPattern: "com.vela.*",
            developerCertDERs: [certDER],
            expirationDate: now.addingTimeInterval(86_400 * 30)
        )
        let exactRaw = try SigningTestFixtures.makeMobileProvision(
            uuid: "CCCC-EXACT-3",
            name: "Exact Profile",
            teamID: "TEAM123456",
            bundleIDPattern: "com.vela.reader",
            developerCertDERs: [certDER],
            expirationDate: now.addingTimeInterval(86_400 * 10)
        )
        let expiredExactRaw = try SigningTestFixtures.makeMobileProvision(
            uuid: "DDDD-EXPIRED-4",
            name: "Expired Exact",
            teamID: "TEAM123456",
            bundleIDPattern: "com.vela.expired",
            developerCertDERs: [certDER],
            expirationDate: now.addingTimeInterval(-60)
        )

        let fileStore = AtomicFileStore(rootDirectory: root)
        let store1 = ProvisioningProfileStore(fileStore: fileStore)
        _ = try await store1.importProfile(data: wildcardRaw, importedAt: now)
        _ = try await store1.importProfile(data: scopedRaw, importedAt: now)
        let importedExact = try await store1.importProfile(data: exactRaw, importedAt: now)
        _ = try await store1.importProfile(data: expiredExactRaw, importedAt: now)

        // Reload in a brand-new actor instance backed by the same AtomicFileStore
        let store2 = ProvisioningProfileStore(fileStore: AtomicFileStore(rootDirectory: root))
        let reloaded = try await store2.loadPersistedProfiles()
        #expect(reloaded.count == 4)

        // Raw bytes must be preserved verbatim (including CMS header/trailer, never re-serialized XML)
        let loadedExactBytes = try await store2.rawProfileData(forID: importedExact.id)
        #expect(loadedExactBytes == exactRaw)

        // Exact match beats scoped wildcard and '*' wildcard
        let exactMatch = await store2.bestMatchingProfile(
            forBundleID: "com.vela.reader",
            certificateFingerprintSHA256: certSHA256,
            teamID: "TEAM123456",
            now: now
        )
        #expect(exactMatch?.id == "CCCC-EXACT-3")

        // Scoped wildcard beats '*' wildcard (and SHA-1 fingerprint works too)
        let scopedMatch = await store2.bestMatchingProfile(
            forBundleID: "com.vela.notes",
            certificateFingerprintSHA256: certSHA1,
            teamID: "TEAM123456",
            now: now
        )
        #expect(scopedMatch?.id == "BBBB-SCOPED-2")

        // Catch-all wildcard matches unrelated bundle ID when exact/scoped don't apply
        let wildMatch = await store2.bestMatchingProfile(
            forBundleID: "org.other.app",
            certificateFingerprintSHA256: certSHA256,
            teamID: "TEAM123456",
            now: now
        )
        #expect(wildMatch?.id == "AAAA-WILD-1")

        // Wrong team or wrong cert rejects all
        let wrongTeam = await store2.bestMatchingProfile(
            forBundleID: "com.vela.reader",
            certificateFingerprintSHA256: certSHA256,
            teamID: "WRONGTEAM9",
            now: now
        )
        #expect(wrongTeam == nil)

        let wrongCert = await store2.bestMatchingProfile(
            forBundleID: "com.vela.reader",
            certificateFingerprintSHA256: String(repeating: "F", count: 64),
            teamID: "TEAM123456",
            now: now
        )
        #expect(wrongCert == nil)

        // Removal deletes raw file and updates persisted index
        try await store2.removeProfile(id: "CCCC-EXACT-3")
        let afterRemove = await store2.bestMatchingProfile(
            forBundleID: "com.vela.reader",
            certificateFingerprintSHA256: certSHA256,
            teamID: "TEAM123456",
            now: now
        )
        #expect(afterRemove?.id == "BBBB-SCOPED-2")
    }

    @Test("EntitlementRebaser resolves wildcards, rebases keychain prefixes, intersects groups, and strips unauthorized keys")
    func entitlementRebaserWildcardAndIntersection() throws {
        let profileData = try SigningTestFixtures.makeMobileProvision(
            teamID: "NEWTEAM999",
            appIDPrefix: "PREFIX9999",
            bundleIDPattern: "*",
            getTaskAllow: true,
            appGroups: ["group.shared.allowed", "group.shared.extra"],
            keychainGroups: ["PREFIX9999.*"]
        )
        let existingExecEnts: [String: Any] = [
            "application-identifier": "OLDTEAM111.com.old.app",
            "com.apple.security.application-groups": ["group.shared.allowed", "group.unauthorized.removed"],
            "keychain-access-groups": ["OLDTEAM111.com.old.shared"],
            "com.apple.security.cs.allow-jit": true,
            "com.apple.private.forbidden-capability": true,
        ]

        let rebased = try EntitlementRebaser.rebase(
            mobileProvisionData: profileData,
            mappedBundleID: "com.vela.rebased",
            existingExecutableEntitlements: existingExecEnts
        )
        #expect(rebased.resolvedApplicationIdentifier == "PREFIX9999.com.vela.rebased")

        let obj = try PropertyListSerialization.propertyList(from: rebased.xmlData, options: [], format: nil)
        let dict = try #require(obj as? [String: Any])
        #expect(dict["application-identifier"] as? String == "PREFIX9999.com.vela.rebased")
        #expect(dict["com.apple.developer.team-identifier"] as? String == "NEWTEAM999")
        #expect(dict["com.apple.security.application-groups"] as? [String] == ["group.shared.allowed"])
        #expect(dict["keychain-access-groups"] as? [String] == ["PREFIX9999.com.old.shared"])
        #expect(dict["com.apple.security.cs.allow-jit"] == nil)
        #expect(dict["com.apple.private.forbidden-capability"] == nil)
        #expect(rebased.derData.first == 0x70)
    }

    @Test("CodeResourcesBuilder computes v2 SHA-1/SHA-256 digests, marks *.lproj optional, handles symlinks, and excludes metadata")
    func codeResourcesBuilderV2Generation() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-res-\(UUID().uuidString)")
        let appURL = root.appendingPathComponent("Demo.app", isDirectory: true)
        try fm.createDirectory(at: appURL.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try fm.createDirectory(at: appURL.appendingPathComponent("en.lproj"), withIntermediateDirectories: true)
        try fm.createDirectory(at: appURL.appendingPathComponent("Base.lproj"), withIntermediateDirectories: true)
        try fm.createDirectory(at: appURL.appendingPathComponent("_CodeSignature"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let infoPlist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.vela.demo", "CFBundleExecutable": "Demo"],
            format: .xml,
            options: 0
        )
        try infoPlist.write(to: appURL.appendingPathComponent("Info.plist"))
        try Data("APPL????".utf8).write(to: appURL.appendingPathComponent("PkgInfo"))
        try Data("EXEC".utf8).write(to: appURL.appendingPathComponent("Demo"))
        try Data("STALE".utf8).write(to: appURL.appendingPathComponent("_CodeSignature/CodeResources"))

        let assetBytes = Data("Vela asset content".utf8)
        try assetBytes.write(to: appURL.appendingPathComponent("Resources/data.txt"))
        try Data("\"k\" = \"v\";".utf8).write(to: appURL.appendingPathComponent("en.lproj/Localizable.strings"))
        try Data("base".utf8).write(to: appURL.appendingPathComponent("Base.lproj/Main.strings"))
        try Data("ignore".utf8).write(to: appURL.appendingPathComponent(".DS_Store"))
        try fm.createSymbolicLink(
            atPath: appURL.appendingPathComponent("Resources/link.txt").path,
            withDestinationPath: "data.txt"
        )

        let built = try CodeResourcesBuilder.build(bundleURL: appURL, mainExecutableName: "Demo")
        #expect(fm.fileExists(atPath: built.fileURL.path))
        #expect(built.sha256Digest == Data(SHA256.hash(data: built.plistData)))

        let parsedObj = try PropertyListSerialization.propertyList(from: built.plistData, options: [], format: nil)
        let rootDict = try #require(parsedObj as? [String: Any])
        let files = try #require(rootDict["files"] as? [String: Any])
        let files2 = try #require(rootDict["files2"] as? [String: Any])

        // Excluded entries must not appear
        #expect(files2["Info.plist"] == nil)
        #expect(files2["PkgInfo"] == nil)
        #expect(files2["Demo"] == nil)
        #expect(files2["_CodeSignature/CodeResources"] == nil)
        #expect(files2[".DS_Store"] == nil)

        // Regular file has exact SHA-1 and SHA-256
        #expect(files["Resources/data.txt"] as? Data == Data(Insecure.SHA1.hash(data: assetBytes)))
        let dataV2 = try #require(files2["Resources/data.txt"] as? [String: Any])
        #expect(dataV2["hash"] as? Data == Data(Insecure.SHA1.hash(data: assetBytes)))
        #expect(dataV2["hash2"] as? Data == Data(SHA256.hash(data: assetBytes)))

        // *.lproj is optional; Base.lproj is required
        let enEntry = try #require(files2["en.lproj/Localizable.strings"] as? [String: Any])
        #expect(enEntry["optional"] as? Bool == true)
        let baseEntry = try #require(files2["Base.lproj/Main.strings"] as? [String: Any])
        #expect(baseEntry["optional"] == nil)

        // Symlink preserved
        let linkEntry = try #require(files2["Resources/link.txt"] as? [String: Any])
        #expect(linkEntry["symlink"] as? String == "data.txt")
    }

    #if os(macOS)
    @Test("PureSwiftCodeSigner ad-hoc signs a real macOS Mach-O .app bundle and passes /usr/bin/codesign --verify --deep --strict --verbose=4")
    func adHocBundlePassesSystemCodesignVerify() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-adhoc-\(UUID().uuidString)")
        let appURL = root.appendingPathComponent("TestAdHoc.app", isDirectory: true)
        try fm.createDirectory(at: appURL.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        try fm.createDirectory(at: appURL.appendingPathComponent("en.lproj"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let execURL = appURL.appendingPathComponent("TestAdHoc", isDirectory: false)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: execURL)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: execURL.path)

        let infoPlist: [String: Any] = [
            "CFBundleIdentifier": "com.vela.test.adhoc",
            "CFBundleName": "TestAdHoc",
            "CFBundleExecutable": "TestAdHoc",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try infoData.write(to: appURL.appendingPathComponent("Info.plist"))
        try Data("sealed payload".utf8).write(to: appURL.appendingPathComponent("Assets/payload.txt"))
        try Data("\"hello\" = \"world\";".utf8).write(to: appURL.appendingPathComponent("en.lproj/Localizable.strings"))

        let entitlements: [String: Any] = [
            "application-identifier": "TEAM123456.com.vela.test.adhoc",
            "com.apple.developer.team-identifier": "TEAM123456",
            "get-task-allow": true,
        ]
        let signer = PureSwiftCodeSigner()
        let signed = try signer.signBundle(
            at: appURL,
            credential: nil,
            explicitEntitlements: entitlements
        )
        #expect(signed.evidence.hasEmbeddedSignature)
        #expect(signed.evidence.codeDirectoryIdentifier == "com.vela.test.adhoc")
        #expect(signed.evidence.entitlements.getTaskAllow == true)

        let verify = try Self.runCodesign(arguments: ["--verify", "--deep", "--strict", "--verbose=4", appURL.path])
        #expect(
            verify.exitCode == 0,
            "codesign --verify failed (status \(verify.exitCode)): \(verify.combinedOutput)"
        )

        let entCheck = try Self.runCodesign(arguments: ["-d", "--entitlements", ":-", appURL.path])
        #expect(entCheck.exitCode == 0)
        #expect(entCheck.combinedOutput.contains("TEAM123456.com.vela.test.adhoc"))
    }

    @Test("PureSwiftCodeSigner end-to-end CMS PKCS#7 IPA signing customizes, rebases entitlements, repacks, and parses cleanly in /usr/bin/codesign -dvvv")
    func endToEndCMSIPASigningAndCodesignDisplay() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-cms-ipa-\(UUID().uuidString)")
        let sourceTree = root.appendingPathComponent("SourceTree", isDirectory: true)
        let appDir = sourceTree.appendingPathComponent("Payload/Sample.app", isDirectory: true)
        let widgetDir = appDir.appendingPathComponent("PlugIns/Widget.appex", isDirectory: true)
        let removedDir = appDir.appendingPathComponent("PlugIns/OptionalWatch.appex", isDirectory: true)
        let frameworkDir = appDir.appendingPathComponent("Frameworks/Helper.framework", isDirectory: true)

        for dir in [
            appDir.appendingPathComponent("Assets"),
            widgetDir,
            removedDir,
            frameworkDir,
        ] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }

        let trueBinary = URL(fileURLWithPath: "/usr/bin/true")
        for execURL in [
            appDir.appendingPathComponent("Sample"),
            widgetDir.appendingPathComponent("Widget"),
            removedDir.appendingPathComponent("OptionalWatch"),
            frameworkDir.appendingPathComponent("Helper"),
        ] {
            try fm.copyItem(at: trueBinary, to: execURL)
            try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: execURL.path)
        }

        try Self.writeInfoPlist([
            "CFBundleIdentifier": "com.orig.sample",
            "CFBundleDisplayName": "Original Sample",
            "CFBundleName": "Sample",
            "CFBundleExecutable": "Sample",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        ], to: appDir.appendingPathComponent("Info.plist"))
        try Data("hello ipa".utf8).write(to: appDir.appendingPathComponent("Assets/hello.txt"))

        try Self.writeInfoPlist([
            "CFBundleIdentifier": "com.orig.sample.widget",
            "CFBundleExecutable": "Widget",
            "CFBundlePackageType": "XPC!",
            "WKCompanionAppBundleIdentifier": "com.orig.sample",
        ], to: widgetDir.appendingPathComponent("Info.plist"))

        try Self.writeInfoPlist([
            "CFBundleIdentifier": "com.orig.sample.optional",
            "CFBundleExecutable": "OptionalWatch",
            "CFBundlePackageType": "XPC!",
        ], to: removedDir.appendingPathComponent("Info.plist"))

        try Self.writeInfoPlist([
            "CFBundleIdentifier": "com.orig.sample.helper",
            "CFBundleExecutable": "Helper",
            "CFBundlePackageType": "FMWK",
        ], to: frameworkDir.appendingPathComponent("Info.plist"))

        let sourceIPA = root.appendingPathComponent("Original.ipa")
        _ = try ZIPArchiveWriter().writeArchive(from: sourceTree, to: sourceIPA)
        let untouchedDigest = try ArchiveSafetyValidator.streamingSHA256(of: sourceIPA)

        let (credential, certDER) = try Self.makeEphemeralRSACredential(
            commonName: "Apple Development: Vela CI Test",
            teamID: "VELA123456"
        )

        let rawProfile = try SigningTestFixtures.makeMobileProvision(
            uuid: "CMS-PROFILE-UUID",
            name: "Vela Wildcard Dev",
            teamID: "VELA123456",
            appIDPrefix: "VELA123456",
            bundleIDPattern: "*",
            getTaskAllow: true,
            appGroups: ["group.vela.shared"],
            keychainGroups: ["VELA123456.*"],
            developerCertDERs: [certDER],
            expirationDate: Date().addingTimeInterval(86_400 * 30)
        )

        let customOptions = IPACustomizationOptions(
            customDisplayName: "Vela Custom App",
            customBundleIdentifier: "com.vela.customized.app",
            removedExtensionBundleIDs: ["com.orig.sample.optional"]
        )

        let outputIPA = root.appendingPathComponent("Signed.ipa")
        let workDir = root.appendingPathComponent("Work", isDirectory: true)
        let signer = PureSwiftCodeSigner()
        let summary = try signer.signIPAArchive(
            sourceIPAURL: sourceIPA,
            outputIPAURL: outputIPA,
            workingDirectory: workDir,
            credential: credential,
            rawProfilesByBundleID: ["*": rawProfile],
            customizationOptions: customOptions,
            customIconPNGData: nil
        )

        // Source IPA untouched; inside-out signing order places widget before main app
        #expect(try ArchiveSafetyValidator.streamingSHA256(of: sourceIPA) == untouchedDigest)
        #expect(summary.signedTargetsInOrder == ["com.vela.customized.app.widget", "com.vela.customized.app"])
        #expect(summary.resolvedBundleMappings["com.orig.sample"] == "com.vela.customized.app")
        #expect(summary.resolvedBundleMappings["com.orig.sample.widget"] == "com.vela.customized.app.widget")

        // Unpack signed IPA and verify structure, embedded profiles, entitlements, and codesign -dvvv
        let verifyDir = root.appendingPathComponent("ExtractedSigned", isDirectory: true)
        _ = try ZIPArchiveExtractor().extract(archiveURL: outputIPA, to: verifyDir)

        let extractedApp = verifyDir.appendingPathComponent("Payload/Sample.app")
        let extractedWidget = extractedApp.appendingPathComponent("PlugIns/Widget.appex")
        let extractedFramework = extractedApp.appendingPathComponent("Frameworks/Helper.framework")

        #expect(!fm.fileExists(atPath: extractedApp.appendingPathComponent("PlugIns/OptionalWatch.appex").path))
        #expect(try Data(contentsOf: extractedApp.appendingPathComponent("embedded.mobileprovision")) == rawProfile)
        #expect(try Data(contentsOf: extractedWidget.appendingPathComponent("embedded.mobileprovision")) == rawProfile)
        #expect(!fm.fileExists(atPath: extractedFramework.appendingPathComponent("embedded.mobileprovision").path))

        let mainInfoObj = try PropertyListSerialization.propertyList(
            from: try Data(contentsOf: extractedApp.appendingPathComponent("Info.plist")),
            options: [],
            format: nil
        )
        let mainInfo = try #require(mainInfoObj as? [String: Any])
        #expect(mainInfo["CFBundleDisplayName"] as? String == "Vela Custom App")
        #expect(mainInfo["CFBundleIdentifier"] as? String == "com.vela.customized.app")

        let widgetInfoObj = try PropertyListSerialization.propertyList(
            from: try Data(contentsOf: extractedWidget.appendingPathComponent("Info.plist")),
            options: [],
            format: nil
        )
        let widgetInfo = try #require(widgetInfoObj as? [String: Any])
        #expect(widgetInfo["CFBundleIdentifier"] as? String == "com.vela.customized.app.widget")
        #expect(widgetInfo["WKCompanionAppBundleIdentifier"] as? String == "com.vela.customized.app")

        let evidence = try MachOEntitlementReader.read(from: try Data(contentsOf: extractedApp.appendingPathComponent("Sample")))
        #expect(evidence.codeDirectoryIdentifier == "com.vela.customized.app")
        #expect(evidence.codeDirectoryTeamID == "VELA123456")
        #expect(evidence.leafCertificateFingerprint == credential.certificateInfo.sha256Fingerprint)
        #expect(evidence.entitlements.applicationIdentifier == "VELA123456.com.vela.customized.app")
        #expect(evidence.entitlements.teamIdentifier == "VELA123456")
        #expect(evidence.entitlements.appGroups == ["group.vela.shared"])

        let display = try Self.runCodesign(arguments: ["-dvvv", "--arch", "arm64e", extractedApp.path])
        #expect(display.exitCode == 0, "codesign -dvvv failed: \(display.combinedOutput)")
        #expect(display.combinedOutput.contains("Identifier=com.vela.customized.app"))
        #expect(display.combinedOutput.contains("TeamIdentifier=VELA123456"))
        #expect(display.combinedOutput.contains("CDHash=\(summary.mainAppCDHashHex)"))
        #expect(display.combinedOutput.contains("Info.plist entries="))
        #expect(display.combinedOutput.contains("Sealed Resources version=2"))
        #expect(display.combinedOutput.contains("CMSDigestType=2"))
        #expect(evidence.leafCertificateTeamOU == "VELA123456")

        // Verify IPASignaturePipeline.executeArchiveSigning integrates cleanly + reuses cache
        let parsedProfile = try ProvisioningProfileReader.parse(profileData: rawProfile)
        let identityRecord = SigningIdentityRecord(
            fingerprintSHA256: credential.certificateInfo.sha256Fingerprint,
            commonName: credential.certificateInfo.commonName ?? "Test",
            teamID: "VELA123456",
            notAfter: Date().addingTimeInterval(86_400 * 300),
            hasPrivateKey: true,
            trustStatus: .valid,
            keychainAccount: "p12-test"
        )
        let pipeline = IPASignaturePipeline(workspaceRoot: root.appendingPathComponent("PipelineWork"))
        let pipeReq = SigningPipelineRequest(
            sourceIPAURL: sourceIPA,
            appName: "Sample",
            mainBundleID: "com.orig.sample",
            nestedTargets: [
                SigningTargetDescriptor(
                    relativePath: "Payload/Sample.app",
                    originalBundleID: "com.orig.sample",
                    mappedBundleID: "com.vela.customized.app",
                    depth: 0,
                    isMainApp: true,
                    contentDigestSHA256: "main-hash"
                ),
            ],
            customizationOptions: customOptions,
            identity: identityRecord,
            profilesByTarget: ["com.vela.customized.app": parsedProfile],
            currentOSBuild: "27A100",
            now: Date()
        )
        let archiveReq = ArchiveSigningRequest(
            pipelineRequest: pipeReq,
            credential: credential,
            rawProfilesByBundleID: ["*": rawProfile]
        )
        let firstRun = try await pipeline.executeArchiveSigning(archiveReq)
        #expect(!firstRun.reusedCachedArtifact)
        #expect(fm.fileExists(atPath: firstRun.outputURL.path))
        let secondRun = try await pipeline.executeArchiveSigning(archiveReq)
        #expect(secondRun.reusedCachedArtifact)
        #expect(secondRun.outputDigestSHA256 == firstRun.outputDigestSHA256)
    }

    private static func writeInfoPlist(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url, options: [.atomic])
    }

    private static func runCodesign(arguments: [String]) throws -> (exitCode: Int32, combinedOutput: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = arguments
        let combinedPipe = Pipe()
        process.standardOutput = combinedPipe
        process.standardError = combinedPipe
        try process.run()
        let outputData = combinedPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let combined = String(data: outputData, encoding: .utf8) ?? ""
        return (process.terminationStatus, combined)
    }

    /// Generates an ephemeral in-memory RSA-2048 keypair and cryptographically valid self-signed X.509 v3
    /// code-signing certificate with zero Keychain writes or external CLI tools.
    private static func makeEphemeralRSACredential(
        commonName: String,
        teamID: String
    ) throws -> (LoadedSigningCredential, Data) {
        let keyParams: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: false,
            ],
        ]
        var cfError: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(keyParams as CFDictionary, &cfError),
              let publicKey = SecKeyCopyPublicKey(privateKey),
              let pkcs1PubKey = SecKeyCopyExternalRepresentation(publicKey, &cfError) as Data? else {
            let reason = cfError.map { ($0.takeRetainedValue() as Error).localizedDescription } ?? "Key generation failed."
            throw VelaError.credentialInvalid(stage: "test_keygen", summary: reason, code: "TEST_KEYGEN_FAILED")
        }

        func rdn(oid: [UInt64], value: String) -> Data {
            ASN1DERWriter.set([
                ASN1DERWriter.sequence([
                    ASN1DERWriter.oid(oid),
                    ASN1DERWriter.utf8String(value),
                ]),
            ])
        }

        let sha256WithRSA = ASN1DERWriter.sequence([
            ASN1DERWriter.oid([1, 2, 840, 113549, 1, 1, 11]),
            ASN1DERWriter.null(),
        ])
        let name = ASN1DERWriter.sequence([
            rdn(oid: [2, 5, 4, 3], value: commonName),
            rdn(oid: [2, 5, 4, 11], value: teamID),
            rdn(oid: [2, 5, 4, 10], value: "Vela CI"),
        ])
        let current = Date()
        let validity = ASN1DERWriter.sequence([
            ASN1DERWriter.utcTime(current.addingTimeInterval(-3_600)),
            ASN1DERWriter.utcTime(current.addingTimeInterval(86_400 * 365)),
        ])
        let spki = ASN1DERWriter.sequence([
            ASN1DERWriter.sequence([
                ASN1DERWriter.oid([1, 2, 840, 113549, 1, 1, 1]),
                ASN1DERWriter.null(),
            ]),
            ASN1DERWriter.bitString(pkcs1PubKey),
        ])
        let extensions = ASN1DERWriter.tagged(0xA3, content: ASN1DERWriter.sequence([
            ASN1DERWriter.sequence([
                ASN1DERWriter.oid([2, 5, 29, 19]),
                ASN1DERWriter.boolean(true),
                ASN1DERWriter.octetString(ASN1DERWriter.sequence([])),
            ]),
            ASN1DERWriter.sequence([
                ASN1DERWriter.oid([2, 5, 29, 15]),
                ASN1DERWriter.boolean(true),
                ASN1DERWriter.octetString(ASN1DERWriter.bitString(Data([0x80]), unusedBits: 7)),
            ]),
            ASN1DERWriter.sequence([
                ASN1DERWriter.oid([2, 5, 29, 37]),
                ASN1DERWriter.octetString(ASN1DERWriter.sequence([
                    ASN1DERWriter.oid([1, 3, 6, 1, 5, 5, 7, 3, 3]),
                ])),
            ]),
        ]))

        let tbs = ASN1DERWriter.sequence([
            ASN1DERWriter.tagged(0xA0, content: ASN1DERWriter.integer(2)),
            ASN1DERWriter.integer(bigEndianUnsigned: Data([0x12, 0x34, 0x56, 0x78])),
            sha256WithRSA,
            name,
            validity,
            name,
            spki,
            extensions,
        ])

        guard let sigCF = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, tbs as CFData, &cfError) else {
            let reason = cfError.map { ($0.takeRetainedValue() as Error).localizedDescription } ?? "Cert signing failed."
            throw VelaError.credentialInvalid(stage: "test_certsign", summary: reason, code: "TEST_CERTSIGN_FAILED")
        }
        let certDER = ASN1DERWriter.sequence([tbs, sha256WithRSA, ASN1DERWriter.bitString(sigCF as Data)])
        let certInfo = try X509CertificateParser.parse(derData: certDER)
        let credential = LoadedSigningCredential(
            privateKey: privateKey,
            leafCertificateDER: certDER,
            certificateChainDER: [certDER],
            certificateInfo: certInfo,
            teamIdentifier: teamID
        )
        return (credential, certDER)
    }
    #endif
}
