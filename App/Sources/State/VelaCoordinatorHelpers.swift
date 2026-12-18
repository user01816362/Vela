import CryptoKit
import Foundation
import VelaCore
import VelaSigning
import VelaStore

struct PersistedCatalogIndex: Sendable, Codable {
    let sources: [RegisteredSourceDescriptor]
    let folders: [SourceFolder]
}

enum VelaCatalogPersistenceHelper: Sendable {
    static let indexPath = "Sources/catalog-index.json"

    static func restore(
        into engine: SourceCatalogEngine,
        from fileStore: AtomicFileStore
    ) async -> (sources: [RegisteredSourceDescriptor], folders: [SourceFolder], feeds: [String: AltSourceFeed]) {
        guard let loaded = try? await fileStore.load(PersistedCatalogIndex.self, from: indexPath),
              let index = loaded.value else {
            return ([], [], [:])
        }
        var restoredSources: [RegisteredSourceDescriptor] = []
        var restoredFeeds: [String: AltSourceFeed] = [:]
        for source in index.sources {
            if let registered = try? await engine.registerSource(
                id: source.id,
                feedURL: source.feedURL,
                displayName: source.displayName
            ) {
                restoredSources.append(registered)
            }
            let fileName = SafePath.sanitizeDisplayFilename(source.id, fallback: "source")
            if let cached = try? await fileStore.load(AltSourceFeed.self, from: "Sources/\(fileName).json"),
               let feed = cached.value {
                restoredFeeds[source.id] = feed
            }
        }
        var restoredFolders: [SourceFolder] = []
        for folder in index.folders {
            let created = await engine.createFolder(name: folder.name, sourceIDs: folder.sourceIDs)
            restoredFolders.append(created)
        }
        return (restoredSources, restoredFolders, restoredFeeds)
    }

    static func save(from engine: SourceCatalogEngine, to fileStore: AtomicFileStore) async {
        let index = PersistedCatalogIndex(
            sources: await engine.allRegisteredSources(),
            folders: await engine.allFolders()
        )
        try? await fileStore.save(index, to: indexPath)
    }
}

enum VelaDigestHelper: Sendable {
    static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum VelaDeviceIdentifier: Sendable {
    private static let saltKey = "vela.device.installationSalt"

    static func stableHashedDeviceID() -> String {
        let defaults = UserDefaults.standard
        let salt: String
        if let existing = defaults.string(forKey: saltKey), !existing.isEmpty {
            salt = existing
        } else {
            let generated = UUID().uuidString
            defaults.set(generated, forKey: saltKey)
            salt = generated
        }
        return VelaDigestHelper.sha256Hex("vela-device-v1:\(salt)")
    }
}

public struct VelaBundleAuditResult: Sendable {
    public let hostSnapshot: TargetLayerSnapshot?
    public let extensionSnapshot: TargetLayerSnapshot?
    public let hostAudit: TargetEntitlementAudit?
    public let extensionAudit: TargetEntitlementAudit?
}

enum VelaBundleAuditHelper: Sendable {
    static func resolveKeychainIdentityScope(bundle: Bundle = .main) -> (prefix: String?, baseBundleID: String) {
        let bundleID = bundle.bundleIdentifier ?? "app.vela.ios"
        let prefix = resolveTeamOrAppIDPrefix(in: bundle)
        return (prefix, bundleID)
    }

    static func resolveHostKeychainAccessGroup(bundle: Bundle = .main) -> String? {
        let scope = resolveKeychainIdentityScope(bundle: bundle)
        let hostSuffix = (bundle.object(forInfoDictionaryKey: "VelaHostKeychainSuffix") as? String)
            ?? "\(scope.baseBundleID).host"
        guard let prefix = scope.prefix, !prefix.isEmpty else {
            return nil
        }
        return "\(prefix).\(hostSuffix)"
    }

    static func performLiveSelfAudit(bundle: Bundle = .main) -> VelaBundleAuditResult {
        let fm = FileManager.default
        let hostBundleID = bundle.bundleIdentifier ?? "app.vela.ios"
        let hostSuffix = (bundle.object(forInfoDictionaryKey: "VelaHostKeychainSuffix") as? String)
            ?? "\(hostBundleID).host"

        let hostProfile = readEmbeddedProfile(in: bundle.bundleURL)
        let hostSigned = readSignedExecutable(at: bundle.executableURL)
        let resolvedPrefix = extractPrefix(from: hostSigned, profile: hostProfile)
        let hostOnlyKeychainID = resolvedPrefix.map { "\($0).\(hostSuffix)" } ?? "\(hostBundleID).host"

        let hostAuthorizedGroups = hostSigned?.entitlements.appGroups
            ?? hostProfile?.entitlements.appGroups
            ?? []
        let observedAppGroupAccessible: Bool? = hostAuthorizedGroups.first.map { groupID in
            fm.containerURL(forSecurityApplicationGroupIdentifier: groupID) != nil
        }

        let hostSnapshot = TargetLayerSnapshot(
            targetName: "Vela",
            isInstalled: true,
            expectedBundleID: hostBundleID,
            authorizedProfile: hostProfile,
            signedExecutable: hostSigned,
            observedAppGroupAccessible: observedAppGroupAccessible,
            hostOnlyKeychainGroupIdentifier: hostOnlyKeychainID
        )

        let extURL = (bundle.builtInPlugInsURL ?? bundle.bundleURL.appendingPathComponent("PlugIns", isDirectory: true))
            .appendingPathComponent("VelaLiveProcess.appex", isDirectory: true)
        let extExists = fm.fileExists(atPath: extURL.path)

        let extensionSnapshot: TargetLayerSnapshot
        if extExists {
            let extBundle = Bundle(url: extURL)
            let extBundleID = extBundle?.bundleIdentifier ?? "\(hostBundleID).liveprocess"
            let extProfile = readEmbeddedProfile(in: extURL)
            let extSigned = readSignedExecutable(at: extBundle?.executableURL)
            extensionSnapshot = TargetLayerSnapshot(
                targetName: "VelaLiveProcess",
                isInstalled: true,
                expectedBundleID: extBundleID,
                authorizedProfile: extProfile,
                signedExecutable: extSigned,
                observedAppGroupAccessible: observedAppGroupAccessible,
                hostOnlyKeychainGroupIdentifier: hostOnlyKeychainID
            )
        } else {
            extensionSnapshot = TargetLayerSnapshot(
                targetName: "VelaLiveProcess",
                isInstalled: false,
                expectedBundleID: "\(hostBundleID).liveprocess",
                hostOnlyKeychainGroupIdentifier: hostOnlyKeychainID
            )
        }

        var evidence: [EvidenceItem] = []
        let (hostAudit, extAudit) = TargetEntitlementAuditor.auditHostAndExtension(
            hostSnapshot: hostSnapshot,
            extensionSnapshot: extensionSnapshot,
            evidence: &evidence
        )
        return VelaBundleAuditResult(
            hostSnapshot: hostSnapshot,
            extensionSnapshot: extensionSnapshot,
            hostAudit: hostAudit,
            extensionAudit: extAudit
        )
    }

    private static func resolveTeamOrAppIDPrefix(in bundle: Bundle) -> String? {
        let profile = readEmbeddedProfile(in: bundle.bundleURL)
        if let prefix = profile?.primaryAppIDPrefix ?? profile?.primaryTeamID, !prefix.isEmpty {
            return prefix
        }
        let signed = readSignedExecutable(at: bundle.executableURL)
        return extractPrefix(from: signed, profile: profile)
    }

    private static func extractPrefix(
        from signed: SignedExecutableEvidence?,
        profile: ProvisioningProfileInfo?
    ) -> String? {
        if let appID = signed?.entitlements.applicationIdentifier,
           let split = EntitlementSemantics.splitApplicationIdentifier(appID) {
            return split.prefix
        }
        return signed?.codeDirectoryTeamID
            ?? signed?.entitlements.teamIdentifier
            ?? profile?.primaryAppIDPrefix
            ?? profile?.primaryTeamID
    }

    private static func readEmbeddedProfile(in bundleURL: URL) -> ProvisioningProfileInfo? {
        let profileURL = bundleURL.appendingPathComponent("embedded.mobileprovision", isDirectory: false)
        guard FileManager.default.fileExists(atPath: profileURL.path),
              let data = try? Data(contentsOf: profileURL) else {
            return nil
        }
        return try? ProvisioningProfileReader.parse(profileData: data)
    }

    private static func readSignedExecutable(at executableURL: URL?) -> SignedExecutableEvidence? {
        guard let executableURL,
              FileManager.default.fileExists(atPath: executableURL.path),
              let data = try? Data(contentsOf: executableURL, options: [.mappedIfSafe]),
              let evidence = try? MachOEntitlementReader.read(from: data),
              evidence.hasEmbeddedSignature else {
            return nil
        }
        return evidence
    }
}
