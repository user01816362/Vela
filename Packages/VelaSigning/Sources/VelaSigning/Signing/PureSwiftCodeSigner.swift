import CryptoKit
import Foundation
import VelaCore

public struct SignedArchiveArtifactSummary: Sendable, Codable, Hashable {
    public let outputIPAURL: URL
    public let outputDigestSHA256: String
    public let signedTargetsInOrder: [String]
    public let resolvedBundleMappings: [String: String]
    public let mainAppCDHashHex: String
    public let mainAppEvidence: SignedExecutableEvidence

    public init(
        outputIPAURL: URL,
        outputDigestSHA256: String,
        signedTargetsInOrder: [String],
        resolvedBundleMappings: [String: String],
        mainAppCDHashHex: String,
        mainAppEvidence: SignedExecutableEvidence
    ) {
        self.outputIPAURL = outputIPAURL
        self.outputDigestSHA256 = outputDigestSHA256
        self.signedTargetsInOrder = signedTargetsInOrder
        self.resolvedBundleMappings = resolvedBundleMappings
        self.mainAppCDHashHex = mainAppCDHashHex
        self.mainAppEvidence = mainAppEvidence
    }
}

/// Pure-Swift 6 Apple code signer supporting both full CMS PKCS#7 signing with `.p12` + `.mobileprovision`
/// and ad-hoc signing (`credential == nil`), with single-unpack IPA customization and inside-out sealing.
public struct PureSwiftCodeSigner: TargetCodeSignerProtocol, Sendable {
    private let identityStore: PKCS12IdentityStore?
    private let profileStore: ProvisioningProfileStore?

    public init(
        identityStore: PKCS12IdentityStore? = nil,
        profileStore: ProvisioningProfileStore? = nil
    ) {
        self.identityStore = identityStore
        self.profileStore = profileStore
    }

    public func signBundle(
        at bundleURL: URL,
        bundleIdentifier: String? = nil,
        credential: LoadedSigningCredential?,
        rawMobileProvisionData: Data? = nil,
        explicitEntitlements: [String: Any]? = nil,
        nestedCodeSeals: [String: Data] = [:],
        signingDate: Date = Date()
    ) throws -> SignedMachOResult {
        let resolvedURL = bundleURL.standardizedFileURL
        let isFramework = resolvedURL.pathExtension.lowercased() == "framework"
        let infoURL = resolvedURL.appendingPathComponent("Info.plist", isDirectory: false)
        let infoData = try Data(contentsOf: infoURL)
        guard let infoObj = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil),
              let infoDict = infoObj as? [String: Any] else {
            throw fail("Bundle Info.plist at '\(resolvedURL.lastPathComponent)' is malformed.", "SIGN_INVALID_INFO_PLIST")
        }

        let stem = (resolvedURL.lastPathComponent as NSString).deletingPathExtension
        let executableName = (infoDict["CFBundleExecutable"] as? String) ?? stem
        _ = try SafePath.validatedRelativeComponents(from: executableName)
        let executableURL = resolvedURL.appendingPathComponent(executableName, isDirectory: false)
        let effectiveBundleID = bundleIdentifier ?? (infoDict["CFBundleIdentifier"] as? String) ?? stem

        var xmlEntitlements: Data?
        var derEntitlements: Data?

        if !isFramework {
            if let rawProfile = rawMobileProvisionData {
                let embeddedURL = resolvedURL.appendingPathComponent("embedded.mobileprovision", isDirectory: false)
                try rawProfile.write(to: embeddedURL, options: [.atomic])
                let existingEnts = Self.extractExistingEntitlements(fromExecutableAt: executableURL)
                let rebased = try EntitlementRebaser.rebase(
                    mobileProvisionData: rawProfile,
                    mappedBundleID: effectiveBundleID,
                    existingExecutableEntitlements: existingEnts,
                    teamIDOverride: credential?.teamIdentifier
                )
                xmlEntitlements = rebased.xmlData
                derEntitlements = rebased.derData
            } else if let explicitEntitlements {
                let serialized = try EntitlementRebaser.serialize(
                    entitlements: explicitEntitlements,
                    resolvedApplicationIdentifier: (explicitEntitlements["application-identifier"] as? String) ?? effectiveBundleID
                )
                xmlEntitlements = serialized.xmlData
                derEntitlements = serialized.derData
            }
        }

        let resources = try CodeResourcesBuilder.build(
            bundleURL: resolvedURL,
            mainExecutableName: executableName,
            nestedCodeSeals: nestedCodeSeals
        )
        let infoPlistSHA256 = Data(SHA256.hash(data: infoData))

        let options = MachOSigningOptions(
            identifier: effectiveBundleID,
            teamID: credential?.teamIdentifier,
            infoPlistSHA256: infoPlistSHA256,
            codeResourcesSHA256: resources.sha256Digest,
            entitlementsXMLData: xmlEntitlements,
            entitlementsDERData: derEntitlements,
            credential: credential,
            signingDate: signingDate
        )
        return try MachOCodeSignatureWriter.signExecutable(at: executableURL, options: options)
    }

    public func signIPAArchive(
        sourceIPAURL: URL,
        outputIPAURL: URL,
        workingDirectory: URL,
        credential: LoadedSigningCredential?,
        rawProfilesByBundleID: [String: Data],
        customizationOptions: IPACustomizationOptions = IPACustomizationOptions(),
        customIconPNGData: Data? = nil,
        bundleIDMappings: [String: String] = [:],
        signingDate: Date = Date()
    ) throws -> SignedArchiveArtifactSummary {
        let fm = FileManager.default
        try fm.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        let unpackDir = workingDirectory.appendingPathComponent("unpack-\(UUID().uuidString)", isDirectory: true)
        defer { _ = AtomicFileStore.removeDisposableFile(at: unpackDir, preservedPreviousGoodFile: true) }

        _ = try ZIPArchiveExtractor().extract(archiveURL: sourceIPAURL, to: unpackDir)

        let customized = try IPABundleCustomizer.prepare(
            unpackedDirectory: unpackDir,
            customizationOptions: customizationOptions,
            customIconPNGData: customIconPNGData,
            rawProfilesByBundleID: rawProfilesByBundleID,
            preservedMappings: bundleIDMappings
        )

        var cdHashesByAppRelPath: [String: Data] = [:]
        var signedTargetsOrder: [String] = []
        var mainAppResult: SignedMachOResult?

        for target in customized.signableTargetsInsideOut {
            switch target.kind {
            case .dylib:
                let options = MachOSigningOptions(
                    identifier: target.mappedBundleID,
                    teamID: credential?.teamIdentifier,
                    credential: credential,
                    signingDate: signingDate
                )
                let res = try MachOCodeSignatureWriter.signExecutable(at: target.executableURL, options: options)
                cdHashesByAppRelPath[target.relativePathInApp] = res.cdHash20

            case .framework:
                let nestedSeals = Self.nestedSeals(under: target.relativePathInApp, from: cdHashesByAppRelPath)
                let res = try signBundle(
                    at: target.bundleURL,
                    bundleIdentifier: target.mappedBundleID,
                    credential: credential,
                    rawMobileProvisionData: nil,
                    explicitEntitlements: nil,
                    nestedCodeSeals: nestedSeals,
                    signingDate: signingDate
                )
                cdHashesByAppRelPath[target.relativePathInApp] = res.cdHash20

            case .appExtension, .mainApp:
                let rawProfile = IPABundleCustomizer.resolveProfileData(
                    mappedBundleID: target.mappedBundleID,
                    originalBundleID: target.originalBundleID,
                    rawProfilesByBundleID: rawProfilesByBundleID
                )
                if credential != nil && rawProfile == nil {
                    throw VelaError.credentialMissing(
                        stage: "ipa_signing",
                        summary: "Missing provisioning profile for '\(target.mappedBundleID)'.",
                        action: "Import a matching .mobileprovision profile and try again.",
                        code: "SIGNING_MISSING_PROFILE"
                    )
                }
                let nestedSeals = Self.nestedSeals(under: target.relativePathInApp, from: cdHashesByAppRelPath)
                let res = try signBundle(
                    at: target.bundleURL,
                    bundleIdentifier: target.mappedBundleID,
                    credential: credential,
                    rawMobileProvisionData: rawProfile,
                    explicitEntitlements: nil,
                    nestedCodeSeals: nestedSeals,
                    signingDate: signingDate
                )
                if !target.relativePathInApp.isEmpty {
                    cdHashesByAppRelPath[target.relativePathInApp] = res.cdHash20
                }
                signedTargetsOrder.append(target.mappedBundleID)
                if target.kind == .mainApp {
                    mainAppResult = res
                }
            }
        }

        guard let finalMain = mainAppResult else {
            throw fail("Main app bundle was not signed during IPA archive processing.", "SIGN_MISSING_MAIN_APP")
        }

        _ = try ZIPArchiveWriter().writeArchive(from: unpackDir, to: outputIPAURL)
        let outputDigest = try ArchiveSafetyValidator.streamingSHA256(of: outputIPAURL)
        let cdHashHex = finalMain.cdHash20.map { String(format: "%02x", $0) }.joined()

        return SignedArchiveArtifactSummary(
            outputIPAURL: outputIPAURL,
            outputDigestSHA256: outputDigest,
            signedTargetsInOrder: signedTargetsOrder,
            resolvedBundleMappings: customized.resolvedBundleMappings,
            mainAppCDHashHex: cdHashHex,
            mainAppEvidence: finalMain.evidence
        )
    }

    public func signTarget(
        target: SigningTargetDescriptor,
        stagedIPAURL: URL,
        profile: ProvisioningProfileInfo,
        identity: SigningIdentityRecord
    ) async throws -> String {
        guard let identityStore, let profileStore else {
            throw VelaError.credentialMissing(
                stage: "target_signing",
                summary: "PureSwiftCodeSigner requires configured identity and profile stores for per-target signing.",
                action: "Use executeArchiveSigning(_:) with a LoadedSigningCredential or configure stores on PureSwiftCodeSigner.",
                code: "SIGNER_STORES_UNCONFIGURED"
            )
        }
        let credential = try await identityStore.loadSigningCredential(for: identity.fingerprintSHA256)
        let rawProfile = try await profileStore.rawProfileData(forID: profile.uuid)

        let parentDir = stagedIPAURL.deletingLastPathComponent()
        let tempDir = parentDir.appendingPathComponent("target-sign-\(UUID().uuidString)", isDirectory: true)
        defer { _ = AtomicFileStore.removeDisposableFile(at: tempDir, preservedPreviousGoodFile: true) }

        _ = try ZIPArchiveExtractor().extract(archiveURL: stagedIPAURL, to: tempDir)
        let targetSafe = try SafePath.resolve(relativePath: target.relativePath, inside: tempDir, allowNonexistentLeaf: false)
        _ = try signBundle(
            at: targetSafe.resolvedURL,
            bundleIdentifier: target.mappedBundleID,
            credential: credential,
            rawMobileProvisionData: rawProfile
        )
        _ = try ZIPArchiveWriter().writeArchive(from: tempDir, to: stagedIPAURL)
        return try ArchiveSafetyValidator.streamingSHA256(of: stagedIPAURL)
    }

    private static func nestedSeals(under parentRelPath: String, from allHashes: [String: Data]) -> [String: Data] {
        if parentRelPath.isEmpty {
            return allHashes
        }
        let prefix = parentRelPath + "/"
        var scoped: [String: Data] = [:]
        for (path, hash) in allHashes where path.hasPrefix(prefix) {
            scoped[String(path.dropFirst(prefix.count))] = hash
        }
        return scoped
    }

    private static func extractExistingEntitlements(fromExecutableAt executableURL: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: executableURL),
              let inspection = try? MachOHeaderInspector.inspect(data),
              let slice = inspection.slices.first(where: { $0.architectureName == "arm64e" })
                ?? inspection.slices.first(where: { $0.architectureName == "arm64" })
                ?? inspection.slices.first,
              let sigOff = slice.codeSignatureOffset,
              let sigSize = slice.codeSignatureSize,
              sigSize >= 12 else {
            return nil
        }
        let reader = SafeDataReader(data: data)
        let start = Int(slice.sliceOffset) + Int(sigOff)
        guard let superData = reader.slice(at: start, length: Int(sigSize)) else { return nil }
        let sbReader = SafeDataReader(data: superData)
        guard sbReader.readUInt32BE(at: 0) == CodeDirectoryBuilder.magicSuperBlob,
              let totalLen = sbReader.readUInt32BE(at: 4),
              let count = sbReader.readUInt32BE(at: 8),
              Int(totalLen) <= sbReader.count, count <= 64 else {
            return nil
        }
        for idx in 0..<Int(count) {
            let entryOff = 12 + idx * 8
            guard let slot = sbReader.readUInt32BE(at: entryOff),
                  let off = sbReader.readUInt32BE(at: entryOff + 4),
                  slot == CodeDirectoryBuilder.slotEntitlementsXML,
                  let magic = sbReader.readUInt32BE(at: Int(off)),
                  magic == CodeDirectoryBuilder.magicEntitlementsXML,
                  let len = sbReader.readUInt32BE(at: Int(off) + 4),
                  len > 8,
                  let xmlData = sbReader.slice(at: Int(off) + 8, length: Int(len) - 8),
                  let obj = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil),
                  let dict = obj as? [String: Any] else {
                continue
            }
            return dict
        }
        return nil
    }

    private func fail(_ summary: String, _ code: String) -> VelaError {
        VelaError.archiveUnsafe(stage: "ipa_signing", summary: summary, code: code)
    }
}
