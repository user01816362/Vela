import CryptoKit
import Foundation
import VelaCore

/// Transactional IPA signing and export orchestrator:
/// - Stages work in a unique private directory (original IPA is NEVER modified)
/// - Preserves identity mappings across updates
/// - Rechecks authorization against approved plan after waits (P6)
/// - Verifies artifact reuse cache strictly against all inputs, output integrity, trust, expiry, team & OS
/// - Signs nested targets inside-out (deepest extensions/frameworks first, main app last)
public actor IPASignaturePipeline {
    public static let pipelineVersion = "vela-pipeline-1.0"
    private static let cacheIndexPath = "Pipeline/artifact-cache.json"
    private static let mappingsIndexPath = "Pipeline/bundle-mappings.json"

    private let workspaceRoot: URL
    private let store: AtomicFileStore
    private let targetSigner: any TargetCodeSignerProtocol
    private var artifactCache: [String: CachedSignedArtifact] = [:]
    private var preservedMappingsByApp: [String: [String: String]] = [:]

    public init(workspaceRoot: URL, targetSigner: any TargetCodeSignerProtocol = PureSwiftCodeSigner()) {
        self.workspaceRoot = workspaceRoot.standardizedFileURL
        self.store = AtomicFileStore(rootDirectory: workspaceRoot)
        self.targetSigner = targetSigner
    }

    public func loadPersistedState() async {
        if let cacheResult = try? await store.load([String: CachedSignedArtifact].self, from: Self.cacheIndexPath),
           let loadedCache = cacheResult.value {
            artifactCache = loadedCache
        }
        if let mapResult = try? await store.load([String: [String: String]].self, from: Self.mappingsIndexPath),
           let loadedMappings = mapResult.value {
            preservedMappingsByApp = loadedMappings
        }
    }

    public func preservedMappings(for originalMainBundleID: String) -> [String: String] {
        preservedMappingsByApp[originalMainBundleID] ?? [:]
    }

    /// P6 authorization recheck before commit.
    public func recheckAuthorization(
        approvedPlan: SigningPlanSnapshot,
        currentArtifactDigest: String,
        currentIdentity: SigningIdentityRecord,
        currentProfilesByTarget: [String: ProvisioningProfileInfo],
        appName: String,
        now: Date = Date()
    ) throws {
        try SigningAuthorizationRechecker.recheck(
            approvedPlan: approvedPlan, currentArtifactDigest: currentArtifactDigest,
            currentIdentity: currentIdentity, currentProfilesByTarget: currentProfilesByTarget,
            appName: appName, now: now
        )
    }

    public func execute(_ request: SigningPipelineRequest) async throws -> SignedPackageResult {
        let prepared = try prepareExecution(for: request)
        if let cachedResult = prepared.cachedResult { return cachedResult }

        let stagedSafePath = try SafePath.resolve(relativePath: "Staging/\(UUID().uuidString)/staged.ipa", inside: workspaceRoot)
        let stagingDir = stagedSafePath.resolvedURL.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { _ = AtomicFileStore.removeDisposableFile(at: stagingDir, preservedPreviousGoodFile: true) }
        try fm.copyItem(at: request.sourceIPAURL, to: stagedSafePath.resolvedURL)

        var signedOrder: [String] = []
        do {
            for target in sortedTargetsInsideOut(prepared.activeTargets) {
                let effectiveBundleID = prepared.resolvedMappings[target.originalBundleID] ?? target.mappedBundleID
                guard let profile = request.profilesByTarget[effectiveBundleID]
                    ?? request.profilesByTarget[target.originalBundleID] else {
                    throw VelaError.credentialMissing(
                        stage: "signing_target",
                        summary: "Missing provisioning profile for '\(effectiveBundleID)'.",
                        code: "SIGNING_MISSING_PROFILE"
                    )
                }
                let mappedTarget = SigningTargetDescriptor(
                    relativePath: target.relativePath, originalBundleID: target.originalBundleID,
                    mappedBundleID: effectiveBundleID, depth: target.depth,
                    isMainApp: target.isMainApp, contentDigestSHA256: target.contentDigestSHA256
                )
                _ = try await targetSigner.signTarget(
                    target: mappedTarget, stagedIPAURL: stagedSafePath.resolvedURL,
                    profile: profile, identity: request.identity
                )
                signedOrder.append(effectiveBundleID)
            }
            return try await commitStagedArchive(
                stagedFileURL: stagedSafePath.resolvedURL, request: request,
                prepared: prepared, signedOrder: signedOrder, finalMappings: prepared.resolvedMappings
            )
        } catch {
            _ = AtomicFileStore.removeDisposableFile(at: stagedSafePath.resolvedURL)
            throw error
        }
    }

    /// Executes full single-unpack real code signing via `PureSwiftCodeSigner` with P6 drift checks,
    /// atomic private staging, preserved bundle mappings, and artifact reuse cache verification.
    public func executeArchiveSigning(
        _ request: ArchiveSigningRequest,
        signer: PureSwiftCodeSigner = PureSwiftCodeSigner()
    ) async throws -> SignedPackageResult {
        let baseRequest = request.pipelineRequest
        let prepared = try prepareExecution(for: baseRequest)
        if let cachedResult = prepared.cachedResult { return cachedResult }

        let stagedSafePath = try SafePath.resolve(relativePath: "Staging/\(UUID().uuidString)/signed.ipa", inside: workspaceRoot)
        let stagingDir = stagedSafePath.resolvedURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { _ = AtomicFileStore.removeDisposableFile(at: stagingDir, preservedPreviousGoodFile: true) }

        do {
            let summary = try signer.signIPAArchive(
                sourceIPAURL: baseRequest.sourceIPAURL, outputIPAURL: stagedSafePath.resolvedURL,
                workingDirectory: stagingDir, credential: request.credential,
                rawProfilesByBundleID: request.rawProfilesByBundleID,
                customizationOptions: baseRequest.customizationOptions,
                customIconPNGData: request.customIconPNGData,
                bundleIDMappings: prepared.resolvedMappings, signingDate: baseRequest.now
            )
            var mergedMappings = prepared.resolvedMappings
            for (orig, mapped) in summary.resolvedBundleMappings { mergedMappings[orig] = mapped }
            return try await commitStagedArchive(
                stagedFileURL: stagedSafePath.resolvedURL, request: baseRequest,
                prepared: prepared, signedOrder: summary.signedTargetsInOrder, finalMappings: mergedMappings
            )
        } catch {
            _ = AtomicFileStore.removeDisposableFile(at: stagedSafePath.resolvedURL)
            throw error
        }
    }

    public func invalidateCache(forTeamID teamID: String? = nil) async {
        if let teamID {
            artifactCache = artifactCache.filter { $0.value.signerTeamID != teamID }
        } else {
            artifactCache.removeAll()
        }
        try? await store.save(artifactCache, to: Self.cacheIndexPath)
    }

    private struct PreparedExecution {
        let originalDigest: String
        let activeTargets: [SigningTargetDescriptor]
        let resolvedMappings: [String: String]
        let warnings: [String]
        let cacheKey: SigningArtifactCacheKey
        let cacheHash: String
        let cachedResult: SignedPackageResult?
    }

    private func prepareExecution(for request: SigningPipelineRequest) throws -> PreparedExecution {
        let originalDigest = try ArchiveSafetyValidator.streamingSHA256(of: request.sourceIPAURL)
        let activeTargets = request.nestedTargets.filter {
            !request.customizationOptions.removedExtensionBundleIDs.contains($0.originalBundleID)
        }

        var resolvedMappings = preservedMappingsByApp[request.mainBundleID] ?? [:]
        for target in activeTargets {
            if let overrideMain = request.customizationOptions.customBundleIdentifier, target.isMainApp {
                resolvedMappings[target.originalBundleID] = overrideMain
            } else if resolvedMappings[target.originalBundleID] == nil {
                resolvedMappings[target.originalBundleID] = target.mappedBundleID
            }
        }

        if let approved = request.approvedPlan {
            try recheckAuthorization(
                approvedPlan: approved, currentArtifactDigest: originalDigest,
                currentIdentity: request.identity, currentProfilesByTarget: request.profilesByTarget,
                appName: request.appName, now: request.now
            )
        } else {
            let resolvedTargets = activeTargets.map { target in
                SigningTargetDescriptor(
                    relativePath: target.relativePath, originalBundleID: target.originalBundleID,
                    mappedBundleID: resolvedMappings[target.originalBundleID] ?? target.mappedBundleID,
                    depth: target.depth, isMainApp: target.isMainApp, contentDigestSHA256: target.contentDigestSHA256
                )
            }
            try SigningAuthorizationRechecker.validateCredentials(
                identity: request.identity, profiles: request.profilesByTarget,
                targets: resolvedTargets, now: request.now
            )
        }

        let warnings = request.customizationOptions.consequenceWarnings(
            originalBundleID: request.mainBundleID, availableExtensions: request.availableExtensions
        )
        let cacheKey = buildCacheKey(
            inputDigest: originalDigest, targets: activeTargets, options: request.customizationOptions,
            mappings: resolvedMappings, identity: request.identity, profiles: request.profilesByTarget
        )
        let cacheHash = cacheKey.deterministicHash

        var cachedResult: SignedPackageResult?
        if let cached = try validateCachedArtifact(
            forHash: cacheHash, expectedKey: cacheKey, identity: request.identity,
            currentOSBuild: request.currentOSBuild, now: request.now
        ) {
            let outputPath = try SafePath.resolve(relativePath: cached.outputRelativePath, inside: workspaceRoot)
            cachedResult = SignedPackageResult(
                outputURL: outputPath.resolvedURL, outputDigestSHA256: cached.outputDigestSHA256,
                reusedCachedArtifact: true, originalUntouchedDigest: originalDigest,
                signedTargetsInOrder: sortedTargetsInsideOut(activeTargets).map {
                    resolvedMappings[$0.originalBundleID] ?? $0.mappedBundleID
                },
                preservedBundleMappings: resolvedMappings, wasModifiedOnly: false,
                customizationWarnings: warnings, completedAt: request.now
            )
        }
        return PreparedExecution(
            originalDigest: originalDigest, activeTargets: activeTargets, resolvedMappings: resolvedMappings,
            warnings: warnings, cacheKey: cacheKey, cacheHash: cacheHash, cachedResult: cachedResult
        )
    }

    private func commitStagedArchive(
        stagedFileURL: URL,
        request: SigningPipelineRequest,
        prepared: PreparedExecution,
        signedOrder: [String],
        finalMappings: [String: String]
    ) async throws -> SignedPackageResult {
        let fm = FileManager.default
        let outputRelative = "SignedOutputs/\(prepared.cacheHash).ipa"
        let outputSafePath = try SafePath.resolve(relativePath: outputRelative, inside: workspaceRoot)
        try fm.createDirectory(at: outputSafePath.resolvedURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        if fm.fileExists(atPath: outputSafePath.resolvedURL.path) {
            _ = try fm.replaceItemAt(
                outputSafePath.resolvedURL, withItemAt: stagedFileURL,
                backupItemName: nil, options: .usingNewMetadataOnly
            )
        } else {
            try fm.moveItem(at: stagedFileURL, to: outputSafePath.resolvedURL)
        }

        let outputDigest = try ArchiveSafetyValidator.streamingSHA256(of: outputSafePath.resolvedURL)
        artifactCache[prepared.cacheHash] = CachedSignedArtifact(
            cacheKey: prepared.cacheKey, outputRelativePath: outputRelative, outputDigestSHA256: outputDigest,
            signedAt: request.now, signerTeamID: request.identity.teamID,
            osBuildAtSigning: request.currentOSBuild, targetExpiries: request.profilesByTarget.mapValues(\.expirationDate)
        )
        preservedMappingsByApp[request.mainBundleID] = finalMappings
        try? await store.save(artifactCache, to: Self.cacheIndexPath)
        try? await store.save(preservedMappingsByApp, to: Self.mappingsIndexPath)

        return SignedPackageResult(
            outputURL: outputSafePath.resolvedURL, outputDigestSHA256: outputDigest,
            reusedCachedArtifact: false, originalUntouchedDigest: prepared.originalDigest,
            signedTargetsInOrder: signedOrder, preservedBundleMappings: finalMappings,
            wasModifiedOnly: false, customizationWarnings: prepared.warnings, completedAt: request.now
        )
    }

    private func validateCachedArtifact(
        forHash hash: String, expectedKey: SigningArtifactCacheKey,
        identity: SigningIdentityRecord, currentOSBuild: String, now: Date
    ) throws -> CachedSignedArtifact? {
        guard let cached = artifactCache[hash],
              cached.cacheKey == expectedKey,
              cached.signerTeamID == identity.teamID,
              cached.osBuildAtSigning == currentOSBuild,
              identity.trustStatus == .valid,
              !identity.isExpired(at: now) else { return nil }

        if cached.targetExpiries.values.contains(where: { now >= $0 }) {
            artifactCache.removeValue(forKey: hash)
            return nil
        }

        let path = try SafePath.resolve(relativePath: cached.outputRelativePath, inside: workspaceRoot)
        guard FileManager.default.fileExists(atPath: path.resolvedURL.path),
              let actualDigest = try? ArchiveSafetyValidator.streamingSHA256(of: path.resolvedURL),
              actualDigest == cached.outputDigestSHA256 else {
            artifactCache.removeValue(forKey: hash)
            return nil
        }
        return cached
    }

    private func buildCacheKey(
        inputDigest: String, targets: [SigningTargetDescriptor], options: IPACustomizationOptions,
        mappings: [String: String], identity: SigningIdentityRecord, profiles: [String: ProvisioningProfileInfo]
    ) -> SigningArtifactCacheKey {
        let nestedDigests = Dictionary(targets.map { ($0.relativePath, $0.contentDigestSHA256) }, uniquingKeysWith: { _, latest in latest })
        let activeIDs = Set(targets.map(\.originalBundleID))
        let scopedMappings = mappings.filter { activeIDs.contains($0.key) }
        return SigningArtifactCacheKey(
            inputIPADigest: inputDigest, nestedCodeDigests: nestedDigests, customizationOptions: options,
            bundleIDMappings: scopedMappings, signerFingerprint: identity.fingerprintSHA256,
            profileDigestsByTarget: profiles.mapValues(\.profileDigestSHA256), pipelineVersion: Self.pipelineVersion
        )
    }

    private func sortedTargetsInsideOut(_ targets: [SigningTargetDescriptor]) -> [SigningTargetDescriptor] {
        targets.sorted { lhs, rhs in
            if lhs.isMainApp != rhs.isMainApp { return !lhs.isMainApp }
            if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
            return lhs.relativePath < rhs.relativePath
        }
    }
}
