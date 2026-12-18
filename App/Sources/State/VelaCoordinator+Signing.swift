import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem
import VelaSigning

/// FileDocument wrapper streaming a genuinely signed `.ipa` archive for SwiftUI `.fileExporter`.
public struct VelaSignedIPADocument: FileDocument {
    public static var ipaContentType: UTType {
        UTType("com.apple.itunes.ipa") ?? UTType(filenameExtension: "ipa") ?? .data
    }
    public static var readableContentTypes: [UTType] { [.data] }
    public static var writableContentTypes: [UTType] { [ipaContentType] }

    public let fileURL: URL?
    public let fallbackData: Data

    public init(fileURL: URL) { self.fileURL = fileURL; self.fallbackData = Data() }
    public init(configuration: ReadConfiguration) throws {
        self.fileURL = nil
        self.fallbackData = configuration.file.regularFileContents ?? Data()
    }
    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        if let fileURL { return try FileWrapper(url: fileURL, options: []) }
        return FileWrapper(regularFileWithContents: fallbackData)
    }
}

/// Verified cryptographic output produced by `VelaAppCoordinator.signAndExportStagedImport`.
public struct SignedExportOutcome: Sendable, Equatable {
    public let jobID: UUID
    public let signedIPAURL: URL
    public let suggestedFilename: String
    public let outputDigestSHA256: String
    public let signedTargets: [String]
    public let mainAppCDHashHex: String
    public let record: AppRecord
}

@MainActor
@Observable
final class VelaSigningSessionStore {
    private static var sessionsByRootPath: [String: VelaSigningSessionStore] = [:]
    var provisioningProfiles: [StoredProvisioningProfile] = []
    var stagedCustomIconPNGByID: [UUID: Data] = [:]
    let profileStore: ProvisioningProfileStore
    let signaturePipeline: IPASignaturePipeline
    var hasLoadedProfiles = false
    var hasLoadedPipelineState = false

    init(fileStore: AtomicFileStore, identityStore: PKCS12IdentityStore) {
        let profiles = ProvisioningProfileStore(fileStore: fileStore)
        self.profileStore = profiles
        self.signaturePipeline = IPASignaturePipeline(
            workspaceRoot: fileStore.rootDirectory.appendingPathComponent("SigningWorkspace", isDirectory: true),
            targetSigner: PureSwiftCodeSigner(identityStore: identityStore, profileStore: profiles)
        )
    }

    static func session(for coordinator: VelaAppCoordinator) -> VelaSigningSessionStore {
        let key = coordinator.fileStore.rootDirectory.standardizedFileURL.path
        if let existing = sessionsByRootPath[key] { return existing }
        let created = VelaSigningSessionStore(fileStore: coordinator.fileStore, identityStore: coordinator.identityStore)
        sessionsByRootPath[key] = created
        return created
    }
}

extension VelaAppCoordinator {
    var signingSession: VelaSigningSessionStore { VelaSigningSessionStore.session(for: self) }
    public var storedProvisioningProfiles: [StoredProvisioningProfile] { signingSession.provisioningProfiles }
    public var provisioningProfileStore: ProvisioningProfileStore { signingSession.profileStore }
    public var signaturePipeline: IPASignaturePipeline { signingSession.signaturePipeline }
    public func stagedCustomIconPNGData(for id: UUID) -> Data? { signingSession.stagedCustomIconPNGByID[id] }
    public func setStagedCustomIconPNGData(_ data: Data?, for id: UUID) { signingSession.stagedCustomIconPNGByID[id] = data }

    @discardableResult
    public func loadStoredProvisioningProfiles() async -> [StoredProvisioningProfile] {
        let session = signingSession
        let loaded: [StoredProvisioningProfile]
        if let persisted = try? await session.profileStore.loadPersistedProfiles() {
            loaded = persisted
        } else {
            loaded = await session.profileStore.allProfiles()
        }
        session.provisioningProfiles = loaded
        session.hasLoadedProfiles = true
        return loaded
    }

    public func importProvisioningProfile(from url: URL) async throws -> StoredProvisioningProfile {
        let session = await ensureProfilesLoaded()
        let rawBytes = try await Task.detached(priority: .userInitiated) {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            return try Data(contentsOf: url)
        }.value
        let stored = try await session.profileStore.importProfile(data: rawBytes)
        session.provisioningProfiles = await session.profileStore.allProfiles()
        await refreshStagedImportReadiness()
        refreshLibraryBanner()
        return stored
    }

    public func removeProvisioningProfile(id: String) async throws {
        let session = await ensureProfilesLoaded()
        try await session.profileStore.removeProfile(id: id)
        session.provisioningProfiles = await session.profileStore.allProfiles()
        await refreshStagedImportReadiness(); refreshLibraryBanner()
    }

    public func matchingProvisioningProfile(forBundleID bundleID: String, identity: SigningIdentityRecord?) async -> StoredProvisioningProfile? {
        let session = await ensureProfilesLoaded()
        return await session.profileStore.bestMatchingProfile(
            forBundleID: bundleID, certificateFingerprintSHA256: identity?.fingerprintSHA256, teamID: identity?.teamID
        )
    }

    public func evaluateCredentialReplacementWarning(incoming: SigningIdentityRecord) async -> CredentialReplacementImpact? {
        let outgoing: SigningIdentityRecord? =
            signingIdentities.first(where: { $0.fingerprintSHA256 != incoming.fingerprintSHA256 && $0.teamID != incoming.teamID })
            ?? signingIdentities.first(where: { $0.fingerprintSHA256 != incoming.fingerprintSHA256 })
            ?? hostEntitlementAudit?.teamID.flatMap { hostTeam in
                guard let incomingTeam = incoming.teamID, hostTeam != incomingTeam else { return nil }
                return SigningIdentityRecord(fingerprintSHA256: "installed-vela-host", commonName: "Installed Vela Host", teamID: hostTeam, hasPrivateKey: false, trustStatus: .valid, keychainAccount: "host-installed")
            }
        guard let outgoing else { return nil }
        let impact = await identityStore.credentialReplacementImpact(replacing: outgoing, with: incoming, installedApps: library.records)
        return (impact.teamChanged || !impact.affectedApps.isEmpty) ? impact : nil
    }

    public func commitP12IdentityImport(p12Data: Data, passphrase: String, allowTeamChange: Bool = false) async throws -> SigningIdentityRecord {
        let record = try await identityStore.importIdentity(
            p12Data: p12Data, passphrase: passphrase, expectedHostTeamID: allowTeamChange ? nil : hostEntitlementAudit?.teamID
        )
        signingIdentities = await identityStore.listIdentities()
        await refreshStagedImportReadiness(); refreshLibraryBanner()
        return record
    }

    public func existingRegisteredAppIDs() -> [RegisteredAppID] {
        var seen: Set<String> = []; var registered: [RegisteredAppID] = []
        for record in library.records {
            let prefix = record.signingTeamID ?? hostEntitlementAudit?.appIDPrefix ?? ""
            let ids = [(record.bundleIdentifier, record.displayName)] + record.embeddedExtensionBundleIDs.map { ($0, $0.split(separator: ".").last.map(String.init) ?? $0) }
            for (bundleID, name) in ids where seen.insert(bundleID).inserted {
                registered.append(RegisteredAppID(identifier: prefix.isEmpty ? bundleID : "\(prefix).\(bundleID)", bundleIdentifier: bundleID, name: name, expiresAt: record.effectiveExpiryDate, isWildcard: false))
            }
        }
        return registered
    }

    public func refreshStagedImportReadiness() async {
        _ = await ensureProfilesLoaded()
        let activeIdentity = signingIdentities.first
        for staged in Array(activity.stagedImports.values) {
            let report = staged.packageReport
            let bundleID = staged.customization.customBundleIdentifier ?? report.bundleIdentifier
            let matched = await matchingProvisioningProfile(forBundleID: bundleID, identity: activeIdentity)
            let extItems = report.embeddedExtensionBundleIDs.map { extID in
                ExtensionCostItem(bundleIdentifier: extID, displayName: extID.split(separator: ".").last.map(String.init) ?? extID, isOptional: true, isIncluded: !staged.customization.removedExtensionBundleIDs.contains(extID), requiresNewAppID: true, existingMapping: nil, lostCapabilityIfRemoved: "Disables this app extension if removed before signing.")
            }
            let ctx = SigningAssessmentContext(
                appName: staged.customization.customDisplayName ?? report.displayName, targetBundleID: bundleID, isFairPlayEncrypted: report.isFairPlayEncrypted,
                hostSnapshot: hostLayerSnapshot, extensionSnapshot: extensionLayerSnapshot, targetProfile: matched?.info, importedIdentity: activeIdentity,
                knownHostTeamID: hostEntitlementAudit?.teamID, remainingKnownSlots: activity.capacitySummary.remainingKnownSlots,
                availableAppIDs: activity.capacitySummary.appIDQuota.availableCount, extensionCosts: extItems, appIDCost: 1 + extItems.filter(\.isIncluded).count
            )
            var refreshed = StagedImportContext(
                id: staged.id, fileURL: staged.fileURL, packageReport: report,
                readinessByOutcome: [.installOnDevice: decisionEngine.assess(outcome: .installOnDevice, context: ctx), .runInVela: decisionEngine.assess(outcome: .runInVela, context: ctx), .signAndExport: decisionEngine.assess(outcome: .signAndExport, context: ctx)],
                recommendedOutcome: staged.recommendedOutcome, customization: staged.customization
            )
            refreshed.selectedOutcome = staged.selectedOutcome
            activity.stageImport(refreshed)
        }
    }

    /// Executes real pure-Swift cryptographic signing via `IPASignaturePipeline` + `PureSwiftCodeSigner`,
    /// never copying an unsigned IPA, and updates live `JobRecord` & `LibraryStore`.
    public func signAndExportStagedImport(
        staged: StagedImportContext, customization: IPACustomizationOptions, customIconPNGData: Data?
    ) async throws -> SignedExportOutcome {
        let session = await ensureProfilesLoaded()
        if !session.hasLoadedPipelineState {
            await session.signaturePipeline.loadPersistedState()
            session.hasLoadedPipelineState = true
        }
        let report = staged.packageReport
        let displayName = customization.customDisplayName ?? report.displayName
        let mappedMainID = customization.customBundleIdentifier ?? report.bundleIdentifier
        let now = Date()
        var job = JobRecord(
            bundleIdentifier: mappedMainID, appName: displayName, outcome: .signAndExport, stage: .preparing,
            teamID: signingIdentities.first?.teamID, artifactDigest: report.sha256Digest,
            progress: .indeterminate(bytesCompleted: 0), reservesDeviceSlot: false
        )
        activity.upsertJob(job)
        do {
            guard !report.isFairPlayEncrypted else { throw VelaError.fairPlayEncrypted(stage: "signing_prepare") }
            let identity = try resolveSigningIdentity(at: now)
            let credential = try await identityStore.loadSigningCredential(for: identity.fingerprintSHA256)
            let pairs = buildSigningTargetPairs(report: report, mappedMainID: mappedMainID, customization: customization)
            let (profilesByTarget, rawProfiles, mainProfile) = try await resolveProfiles(for: pairs, identity: identity, profileStore: session.profileStore, now: now)
            let sourceLocalURL = try await ensureLocalImmutableSourceCopy(for: staged)
            var options = customization
            if let iconData = customIconPNGData, !iconData.isEmpty { options.customIconDigest = VelaDigestHelper.sha256Hex(iconData) }
            job = job.transitioning(to: .signing, progress: .indeterminate(bytesCompleted: report.compressedFileBytes))
            activity.upsertJob(job)
            let signedResult = try await session.signaturePipeline.executeArchiveSigning(
                ArchiveSigningRequest(
                    pipelineRequest: SigningPipelineRequest(
                        sourceIPAURL: sourceLocalURL, appName: displayName, mainBundleID: report.bundleIdentifier,
                        nestedTargets: pairs.map { SigningTargetDescriptor(relativePath: $0.relPath, originalBundleID: $0.original, mappedBundleID: $0.mapped, depth: $0.isMain ? 0 : 1, isMainApp: $0.isMain, contentDigestSHA256: report.sha256Digest) },
                        availableExtensions: report.embeddedExtensionBundleIDs.map { extID in
                            let name = extID.split(separator: ".").last.map(String.init) ?? extID
                            return ExtensionDescriptor(bundleIdentifier: extID, displayName: name, isOptional: true, isSelected: !options.removedExtensionBundleIDs.contains(extID), lostFunctionalityIfRemoved: "Disables \(name) features.")
                        },
                        customizationOptions: options, identity: identity, profilesByTarget: profilesByTarget,
                        currentOSBuild: ProcessInfo.processInfo.operatingSystemVersionString, now: now
                    ),
                    credential: credential, rawProfilesByBundleID: rawProfiles, customIconPNGData: customIconPNGData
                ),
                signer: PureSwiftCodeSigner(identityStore: identityStore, profileStore: session.profileStore)
            )
            return await finalizeSignedExport(
                signedResult: signedResult, report: report, displayName: displayName, mappedMainID: mappedMainID,
                identity: identity, mainProfile: mainProfile, pairs: pairs, customIconPNGData: customIconPNGData,
                customIconDigest: options.customIconDigest, job: job, now: now
            )
        } catch let error as VelaError {
            activity.upsertJob(job.transitioning(to: .failed, error: error)); activity.lastError = error; refreshLibraryBanner()
            throw error
        } catch {
            let wrapped = VelaError(category: .unknown, stage: "ipa_signing", userSummary: "Vela could not complete signing for \(displayName).", correctiveAction: "Verify your signing identity and provisioning profile in Signing Identities & Profiles, then try again.", technicalCode: error.localizedDescription, isRetryable: true)
            activity.upsertJob(job.transitioning(to: .failed, error: wrapped)); activity.lastError = wrapped; refreshLibraryBanner()
            throw wrapped
        }
    }

    private func ensureProfilesLoaded() async -> VelaSigningSessionStore {
        let session = signingSession
        if !session.hasLoadedProfiles { _ = await loadStoredProvisioningProfiles() }
        return session
    }

    private func finalizeSignedExport(
        signedResult: SignedPackageResult, report: IPAPackageReport, displayName: String, mappedMainID: String,
        identity: SigningIdentityRecord, mainProfile: StoredProvisioningProfile?, pairs: [SigningTargetPair],
        customIconPNGData: Data?, customIconDigest: String?, job: JobRecord, now: Date
    ) async -> SignedExportOutcome {
        let rootDir = fileStore.rootDirectory; let outputURL = signedResult.outputURL; let digest = signedResult.outputDigestSHA256
        let (cdHashHex, iconResult, signedSize) = await Task.detached(priority: .userInitiated) {
            let cdHash = Self.extractMainAppCDHashHex(from: outputURL, appBundleDirectory: report.appBundleDirectory, executableName: report.executableName)
            let icon = (customIconPNGData != nil && !(customIconPNGData?.isEmpty ?? true) && customIconDigest != nil)
                ? AppIconCache.persistCustomIconPNG(customIconPNGData ?? Data(), digest: customIconDigest ?? digest, rootDirectory: rootDir)
                : AppIconCache.extractAndPersistIcon(from: outputURL, sha256: digest, rootDirectory: rootDir)
            let size = ((try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size]) as? NSNumber)?.int64Value
            return (cdHash, icon, size)
        }.value
        let finalSize = signedSize ?? report.compressedFileBytes
        let record = AppRecord(
            bundleIdentifier: mappedMainID, displayName: displayName, copyKind: .signedOutput,
            version: AppVersionDescriptor(marketingVersion: report.marketingVersion, buildNumber: report.buildNumber, minimumOSVersion: report.minimumOSVersion, sizeBytes: finalSize, sha256Digest: digest),
            origin: AppOriginProvenance(kind: .filesImport), signingTeamID: identity.teamID, signingCertificateFingerprint: identity.fingerprintSHA256,
            effectiveExpiryDate: [identity.notAfter, mainProfile?.info.expirationDate].compactMap { $0 }.min(), lastVerifiedDate: now,
            archiveRelativePath: "SigningWorkspace/SignedOutputs/\(outputURL.lastPathComponent)",
            iconRelativePath: iconResult.relativePath, iconAccentHex: iconResult.accentHex,
            embeddedExtensionBundleIDs: pairs.filter { !$0.isMain }.map(\.mapped), isFairPlayEncrypted: false
        )
        library.upsert(record)
        var finished = job; finished.appID = record.id
        activity.upsertJob(finished.transitioning(to: .completed, progress: .determinate(bytesCompleted: finalSize, totalBytes: finalSize)))
        refreshLibraryBanner()
        let safeBase = SafePath.sanitizeDisplayFilename(displayName, fallback: "SignedApp")
        let stem = safeBase.lowercased().hasSuffix(".ipa") ? String(safeBase.dropLast(4)) : safeBase
        return SignedExportOutcome(
            jobID: finished.id, signedIPAURL: outputURL, suggestedFilename: "\(stem)-signed.ipa",
            outputDigestSHA256: digest, signedTargets: signedResult.signedTargetsInOrder, mainAppCDHashHex: cdHashHex, record: record
        )
    }

    private func resolveSigningIdentity(at now: Date) throws -> SigningIdentityRecord {
        guard let identity = signingIdentities.first(where: { $0.hasPrivateKey && !$0.isExpired(at: now) }) ?? signingIdentities.first else {
            throw VelaError.credentialMissing(stage: "signing_identity", summary: "No signing identity with a private key is configured.", action: "Open Signing Identities & Profiles to import your .p12 certificate and matching .mobileprovision profile.", code: "SIGNING_NO_IDENTITY")
        }
        guard identity.trustStatus == .valid && !identity.isExpired(at: now) else {
            throw VelaError.credentialInvalid(stage: "signing_identity", summary: "The selected signing identity (\(identity.commonName)) is not currently verified for signing.", action: "Open Signing Identities & Profiles to retry the trust check or import a valid .p12 certificate.", code: "SIGNING_IDENTITY_INVALID")
        }
        return identity
    }

    private typealias SigningTargetPair = (original: String, mapped: String, isMain: Bool, relPath: String)

    private func buildSigningTargetPairs(report: IPAPackageReport, mappedMainID: String, customization: IPACustomizationOptions) -> [SigningTargetPair] {
        let surviving = report.embeddedExtensionBundleIDs.filter { !customization.removedExtensionBundleIDs.contains($0) }
        return [(report.bundleIdentifier, mappedMainID, true, report.appBundleDirectory)] + surviving.map { orig in
            let mapped = (mappedMainID != report.bundleIdentifier && orig.hasPrefix(report.bundleIdentifier + "."))
                ? "\(mappedMainID)\(orig.dropFirst(report.bundleIdentifier.count))" : orig
            return (orig, mapped, false, "\(report.appBundleDirectory)/PlugIns/\(orig).appex")
        }
    }

    private func resolveProfiles(for targets: [SigningTargetPair], identity: SigningIdentityRecord, profileStore: ProvisioningProfileStore, now: Date) async throws -> ([String: ProvisioningProfileInfo], [String: Data], StoredProvisioningProfile?) {
        var infoMap: [String: ProvisioningProfileInfo] = [:]; var rawMap: [String: Data] = [:]; var mainStored: StoredProvisioningProfile?
        for pair in targets {
            guard let stored = await profileStore.bestMatchingProfile(forBundleID: pair.mapped, certificateFingerprintSHA256: identity.fingerprintSHA256, teamID: identity.teamID, now: now) else {
                throw VelaError.credentialMissing(stage: "signing_profile", summary: "No matching provisioning profile is saved for '\(pair.mapped)'.", action: "Open Signing Identities & Profiles to import a non-expired .mobileprovision profile matching '\(pair.mapped)' and your signing key.", code: "SIGNING_PROFILE_MISSING")
            }
            infoMap[pair.mapped] = stored.info
            rawMap[pair.mapped] = try await profileStore.rawProfileData(forID: stored.id)
            if pair.isMain { mainStored = stored }
        }
        return (infoMap, rawMap, mainStored)
    }

    private func ensureLocalImmutableSourceCopy(for staged: StagedImportContext) async throws -> URL {
        let relativePath = "Library/Archives/\(staged.packageReport.sha256Digest).ipa"
        let safePath = try SafePath.resolve(relativePath: relativePath, inside: fileStore.rootDirectory)
        if await fileStore.exists(at: relativePath) { return safePath.resolvedURL }
        let sourceURL = staged.fileURL; let store = fileStore
        try await Task.detached(priority: .userInitiated) {
            let accessed = sourceURL.startAccessingSecurityScopedResource()
            defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
            try await store.saveRawData(try Data(contentsOf: sourceURL, options: [.mappedIfSafe]), to: relativePath)
        }.value
        return safePath.resolvedURL
    }

    private nonisolated static func extractMainAppCDHashHex(from signedIPAURL: URL, appBundleDirectory: String, executableName: String) -> String {
        guard let archiveData = try? Data(contentsOf: signedIPAURL, options: [.mappedIfSafe]) else { return "" }
        let reader = SafeDataReader(data: archiveData)
        guard let entries = try? ZIPArchiveReader.parseCentralDirectory(in: reader, maxEntryCount: 20_000),
              let entry = entries.first(where: { $0.path == "\(appBundleDirectory)/\(executableName)" && !$0.isSymlink }),
              let execData = try? ZIPArchiveReader.extractEntryData(entry, from: reader, maxEntryBytes: 512 * 1024 * 1024),
              let evidence = try? MachOEntitlementReader.read(from: execData),
              let sha256 = evidence.codeDirectorySHA256 else { return "" }
        return String(sha256.prefix(40))
    }
}
