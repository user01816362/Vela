import Foundation
import Security
import Testing
@testable import VelaCore

@Suite("Security, SafePath, EndpointValidator, ArchiveSafety, and AtomicFileStore")
struct SecurityAndStorageTests {
    @Test("KeychainVault fails closed on Keychain error and blocks VelaLiveProcess from hostOnly scope")
    func keychainFailClosedAndProcessBoundary() async throws {
        let memory = InMemoryKeychainStorage()
        let hostVault = KeychainVault(storage: memory, processRole: .hostApp)
        let extVault = KeychainVault(storage: memory, processRole: .liveProcessExtension)

        let hostKey = KeychainItemKey(service: "app.vela.signing", account: "p12-1", scope: .hostOnly)
        try await hostVault.storeSecret(Data("secret-key".utf8), for: hostKey)
        let loaded = try await hostVault.loadSecret(for: hostKey)
        #expect(loaded == Data("secret-key".utf8))

        // Extension MUST be blocked from host-only Keychain scope
        await #expect(throws: VelaError.self) {
            _ = try await extVault.loadSecret(for: hostKey)
        }
        await #expect(throws: VelaError.self) {
            try await extVault.storeSecret(Data("tamper".utf8), for: hostKey)
        }

        // Extension MAY access shared slot 1, but NEVER slot 0 or slot 128
        let validSlot = KeychainItemKey(service: "app.vela.guest", account: "g1", scope: .guestCredentialSlot(1))
        try await extVault.storeSecret(Data("guest-token".utf8), for: validSlot)
        #expect(try await extVault.loadSecret(for: validSlot) == Data("guest-token".utf8))

        let invalidSlot0 = KeychainItemKey(service: "app.vela.guest", account: "g0", scope: .guestCredentialSlot(0))
        await #expect(throws: VelaError.self) {
            try await extVault.storeSecret(Data("nope".utf8), for: invalidSlot0)
        }

        // Fail closed when underlying Keychain returns an error
        await memory.setSimulatedFailure(errSecInteractionNotAllowed)
        await #expect(throws: VelaError.self) {
            try await hostVault.storeSecret(Data("should-not-fallback".utf8), for: hostKey)
        }

        // Scope identifiers match Vela.entitlements (.host, .shared, .shared.<slot>) and auto-bind when configured
        #expect(KeychainScope.hostOnly.accessGroupIdentifier(teamPrefix: "TEAM123", baseIdentifier: "app.vela.ios") == "TEAM123.app.vela.ios.host")
        #expect(KeychainScope.hostOnly.accessGroupIdentifier(teamPrefix: "TEAM123.", baseIdentifier: "app.vela.ios") == "TEAM123.app.vela.ios.host")
        #expect(KeychainScope.guestCredentialSlot(3).accessGroupIdentifier(teamPrefix: "TEAM123", baseIdentifier: "app.vela.ios") == "TEAM123.app.vela.ios.shared.3")

        let boundStorage = InMemoryKeychainStorage()
        let boundVault = KeychainVault(
            storage: boundStorage,
            processRole: .hostApp,
            appIdentifierPrefix: "TEAM123.",
            baseBundleIdentifier: "app.vela.ios"
        )
        try await boundVault.storeSecret(Data("bound".utf8), for: hostKey)
        let boundKeys = await boundStorage.allStoredKeys()
        #expect(boundKeys.first?.accessGroup == "TEAM123.app.vela.ios.host")
    }

    @Test("SafePath blocks traversal, absolute paths, NUL bytes, and escaping symlinks")
    func safePathContainmentAndSymlinkDefense() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-safepath-\(UUID().uuidString)")
        let outside = fm.temporaryDirectory.appendingPathComponent("vela-outside-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: outside)
        }

        // Valid relative path succeeds
        let ok = try SafePath.resolve(relativePath: "nested/file.json", inside: root)
        #expect(ok.relativePath == "nested/file.json")

        // Traversal, absolute, backslash, NUL rejected
        for bad in ["../escape.txt", "/etc/passwd", "a/../../b", "a\\b", "bad\0name", ""] {
            #expect(throws: VelaError.self) {
                _ = try SafePath.resolve(relativePath: bad, inside: root)
            }
        }

        // Ancestor symlink escaping root MUST be rejected
        let symlinkURL = root.appendingPathComponent("link_out")
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: outside)
        #expect(throws: VelaError.self) {
            _ = try SafePath.resolve(relativePath: "link_out/secret.txt", inside: root)
        }

        // Dangling relative and absolute symlinks escaping root MUST throw SAFE_PATH_SYMLINK_ESCAPE
        let danglingRel = root.appendingPathComponent("dangling_rel")
        try fm.createSymbolicLink(atPath: danglingRel.path, withDestinationPath: "../vela-nonexistent-escape/file.txt")
        do {
            _ = try SafePath.resolve(relativePath: "dangling_rel", inside: root)
            Issue.record("Expected SAFE_PATH_SYMLINK_ESCAPE for relative dangling symlink")
        } catch let error as VelaError {
            #expect(error.technicalCode == "SAFE_PATH_SYMLINK_ESCAPE")
        }

        let danglingAbs = root.appendingPathComponent("dangling_abs")
        try fm.createSymbolicLink(atPath: danglingAbs.path, withDestinationPath: "/tmp/vela-never-created-\(UUID().uuidString)")
        do {
            _ = try SafePath.resolve(relativePath: "dangling_abs", inside: root)
            Issue.record("Expected SAFE_PATH_SYMLINK_ESCAPE for absolute dangling symlink")
        } catch let error as VelaError {
            #expect(error.technicalCode == "SAFE_PATH_SYMLINK_ESCAPE")
        }

        // allowNonexistentLeaf: false throws SAFE_PATH_MISSING_LEAF for missing leaf, succeeds for existing leaf
        do {
            _ = try SafePath.resolve(relativePath: "missing.json", inside: root, allowNonexistentLeaf: false)
            Issue.record("Expected SAFE_PATH_MISSING_LEAF when leaf does not exist")
        } catch let error as VelaError {
            #expect(error.technicalCode == "SAFE_PATH_MISSING_LEAF")
        }
        let existingLeaf = root.appendingPathComponent("present.json")
        try Data("{}".utf8).write(to: existingLeaf)
        let resolvedExisting = try SafePath.resolve(relativePath: "present.json", inside: root, allowNonexistentLeaf: false)
        #expect(resolvedExisting.relativePath == "present.json")

        // Display filename sanitizer strips paths cleanly
        #expect(SafePath.sanitizeDisplayFilename("../../Reader.ipa") == "Reader.ipa")
        #expect(SafePath.sanitizeDisplayFilename("..") == "Package.ipa")
    }

    @Test("EndpointValidator enforces HTTPS, blocks SSRF hosts/IPs, and strips credentials on cross-origin redirect (P5)")
    func endpointValidatorSSRFAndRedirects() throws {
        let good = try EndpointValidator.validateExternalHTTPS(try #require(URL(string: "https://apps.example.com/feed.json")))
        #expect(good.host == "apps.example.com")
        #expect(good.origin.port == 443)

        let blockedURLs = [
            "http://apps.example.com/feed.json",
            "file:///etc/passwd",
            "ftp://example.com/a.ipa",
            "https://user:pass@example.com/feed.json",
            "https://localhost/feed.json",
            "https://internal.local/feed.json",
            "https://127.0.0.1/feed.json",
            "https://2130706433/feed.json",       // decimal loopback
            "https://0x7f000001/feed.json",       // hex loopback
            "https://10.0.0.5/feed.json",         // RFC1918
            "https://172.16.4.1/feed.json",       // RFC1918
            "https://192.168.1.10/feed.json",     // RFC1918
            "https://100.64.0.1/feed.json",       // CGNAT
            "https://169.254.169.254/latest",     // link-local metadata
            "https://[::1]/feed.json",            // IPv6 loopback
            "https://[fc00::1]/feed.json",        // IPv6 ULA
            "https://[fe80::1]/feed.json",        // IPv6 link-local
            "https://[::ffff:127.0.0.1]/feed",    // IPv4-mapped loopback
        ]
        for raw in blockedURLs {
            let url = try #require(URL(string: raw))
            #expect(throws: VelaError.self) {
                _ = try EndpointValidator.validateExternalHTTPS(url)
            }
        }

        // P5: Same-origin redirect keeps credentials; cross-origin strips credentials; disallowed host blocks
        let origin = try #require(URL(string: "https://cdn.example.com/v1/app.ipa"))
        let sameOrigin = try #require(URL(string: "https://cdn.example.com/v2/app.ipa"))
        let otherOrigin = try #require(URL(string: "https://mirror.other.org/app.ipa"))
        let ssrfRedirect = try #require(URL(string: "https://127.0.0.1/admin"))

        let sameDecision = EndpointValidator.evaluateRedirect(from: origin, to: sameOrigin)
        #expect(sameDecision.allowed)
        #expect(!sameDecision.stripCredentials)
        #expect(!sameDecision.originChanged)

        let crossDecision = EndpointValidator.evaluateRedirect(from: origin, to: otherOrigin)
        #expect(crossDecision.allowed)
        #expect(crossDecision.stripCredentials)
        #expect(crossDecision.originChanged)

        let policyBlocked = EndpointValidator.evaluateRedirect(
            from: origin,
            to: otherOrigin,
            approvedHosts: ["cdn.example.com"]
        )
        #expect(!policyBlocked.allowed)
        #expect(policyBlocked.stripCredentials)

        let ssrfDecision = EndpointValidator.evaluateRedirect(from: origin, to: ssrfRedirect)
        #expect(!ssrfDecision.allowed)
        #expect(ssrfDecision.stripCredentials)
    }

    @Test("ArchiveSafetyValidator parses deflated IPAs, slices with non-zero startIndex, PlugIns, FAT64, and FairPlay")
    func archiveSafetyValidAndEncryptedIPAs() throws {
        let infoPlist = try CoreTestFixtures.makeInfoPlist()
        let widgetPlist = try CoreTestFixtures.makeInfoPlist(
            bundleID: "com.example.reader.widget",
            displayName: "Reader Widget",
            executable: "Widget"
        )
        let fat64Exec = CoreTestFixtures.makeFat64MachO(slice: CoreTestFixtures.makeThinMachO64(cryptID: 0))

        let ipaData = CoreTestFixtures.makeZIP(entries: [
            .init(path: "Payload/Reader.app/Info.plist", data: infoPlist, deflate: true),
            .init(path: "Payload/Reader.app/Reader", data: fat64Exec, deflate: true),
            .init(path: "Payload/Reader.app/PlugIns/Widget.appex/Info.plist", data: widgetPlist, deflate: true),
        ])

        // Validate via non-zero startIndex slice!
        let sliced = CoreTestFixtures.makeOffsetSlice(of: ipaData, prefixBytes: 29)
        let report = try ArchiveSafetyValidator.validate(archiveData: sliced, availableVolumeBytes: 500_000_000)
        #expect(report.bundleIdentifier == "com.example.reader")
        #expect(report.displayName == "Reader")
        #expect(report.embeddedExtensionBundleIDs == ["com.example.reader.widget"])
        #expect(report.machOInspection.isUniversalFat)
        #expect(!report.isFairPlayEncrypted)

        // FairPlay encrypted executable (cryptid = 1) flagged cleanly without decrypting
        let encryptedExec = CoreTestFixtures.makeThinMachO64(cryptID: 1)
        let encryptedIPA = CoreTestFixtures.makeZIP(entries: [
            .init(path: "Payload/Reader.app/Info.plist", data: infoPlist),
            .init(path: "Payload/Reader.app/Reader", data: encryptedExec),
        ])
        let encReport = try ArchiveSafetyValidator.validate(archiveData: encryptedIPA)
        #expect(encReport.isFairPlayEncrypted)
    }

    @Test("ArchiveSafetyValidator rejects Java class files, zip bombs, traversal, escaping symlinks, and low storage")
    func archiveSafetyRejectsMaliciousPayloads() throws {
        let infoPlist = try CoreTestFixtures.makeInfoPlist()
        let validExec = CoreTestFixtures.makeThinMachO64()

        // 1. Java .class file masquerading as 0xCAFEBABE FAT Mach-O
        let javaIPA = CoreTestFixtures.makeZIP(entries: [
            .init(path: "Payload/Reader.app/Info.plist", data: infoPlist),
            .init(path: "Payload/Reader.app/Reader", data: CoreTestFixtures.makeJavaClassFile()),
        ])
        #expect(throws: VelaError.self) {
            _ = try ArchiveSafetyValidator.validate(archiveData: javaIPA)
        }

        // 2. Zip bomb ratio defense
        let bombIPA = CoreTestFixtures.makeZIP(entries: [
            .init(path: "Payload/Reader.app/Info.plist", data: infoPlist),
            .init(path: "Payload/Reader.app/Reader", data: validExec),
            .init(path: "Payload/Reader.app/bomb.bin", data: Data("tiny".utf8), spoofedUncompressedSize: 20_000_000),
        ])
        #expect(throws: VelaError.self) {
            _ = try ArchiveSafetyValidator.validate(archiveData: bombIPA)
        }

        // 3. Path traversal entry
        let traversalIPA = CoreTestFixtures.makeZIP(entries: [
            .init(path: "Payload/Reader.app/Info.plist", data: infoPlist),
            .init(path: "Payload/Reader.app/../../escape.txt", data: Data("pwn".utf8)),
        ])
        #expect(throws: VelaError.self) {
            _ = try ArchiveSafetyValidator.validate(archiveData: traversalIPA)
        }

        // 4. Escaping symlink inside archive
        let symlinkIPA = CoreTestFixtures.makeZIP(entries: [
            .init(path: "Payload/Reader.app/Info.plist", data: infoPlist),
            .init(path: "Payload/Reader.app/Reader", data: validExec),
            .init(path: "Payload/Reader.app/evil_link", data: Data("../../../../etc/passwd".utf8), isSymlink: true),
        ])
        #expect(throws: VelaError.self) {
            _ = try ArchiveSafetyValidator.validate(archiveData: symlinkIPA)
        }

        // 5. Insufficient volume space before extraction
        let validIPA = CoreTestFixtures.makeZIP(entries: [
            .init(path: "Payload/Reader.app/Info.plist", data: infoPlist),
            .init(path: "Payload/Reader.app/Reader", data: validExec),
        ])
        do {
            _ = try ArchiveSafetyValidator.validate(archiveData: validIPA, availableVolumeBytes: 1024)
            Issue.record("Expected insufficientStorage error")
        } catch let error as VelaError {
            #expect(error.category == .insufficientStorage)
        }
    }

    @Test("AtomicFileStore quarantines corrupt files and handles already-deleted disposable exports safely (P8)")
    func atomicFileStoreQuarantineAndP8Cleanup() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-atomic-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let store = AtomicFileStore(rootDirectory: root)
        try await store.save(["version": "1"], to: "state/config.json")
        let loaded = try await store.load([String: String].self, from: "state/config.json")
        #expect(loaded.value == ["version": "1"])
        #expect(!loaded.wasQuarantined)

        // Corrupt the JSON file; load must quarantine rather than silently erase
        try await store.saveRawData(Data("{corrupt-json".utf8), to: "state/config.json")
        let corruptResult = try await store.load([String: String].self, from: "state/config.json")
        #expect(corruptResult.value == nil)
        #expect(corruptResult.wasQuarantined)
        let quarantinedPath = try #require(corruptResult.quarantineRelativePath)
        #expect(await store.exists(at: quarantinedPath))

        // P8: Cancelling export when disposable URL is nil or already deleted must NOT crash or throw
        let nilReport = AtomicFileStore.removeDisposableFile(at: nil, preservedPreviousGoodFile: true)
        #expect(nilReport.outcome == .alreadyMissing)
        #expect(nilReport.preservedPreviousGoodFile)

        let missingURL = root.appendingPathComponent("already-deleted.ipa")
        let missingReport = AtomicFileStore.removeDisposableFile(at: missingURL, preservedPreviousGoodFile: true)
        #expect(missingReport.outcome == .alreadyMissing)
    }

    @Test("ZIPArchiveReader parses ZIP64 Extra Information Field (0x0001) when 32-bit fields use 0xFFFFFFFF sentinels")
    func zip64ExtraFieldResolution() throws {
        let payload = Data("zip64-payload".utf8)
        let archive = CoreTestFixtures.makeZIP64SingleEntry(path: "Payload/App.app/file.bin", payload: payload)
        let reader = SafeDataReader(data: archive)
        let entries = try ZIPArchiveReader.parseCentralDirectory(in: reader, maxEntryCount: 16)
        #expect(entries.count == 1)
        #expect(entries[0].compressedSize == UInt64(payload.count))
        #expect(entries[0].uncompressedSize == UInt64(payload.count))
        #expect(entries[0].localHeaderOffset == 0)
        #expect(try ZIPArchiveReader.extractEntryData(entries[0], from: reader, maxEntryBytes: 1024) == payload)
    }
}
