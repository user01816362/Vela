import CryptoKit
import Foundation
import VelaCore

public struct StoredProvisioningProfile: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let info: ProvisioningProfileInfo
    public let importedAt: Date
    public let rawFileRelativePath: String

    public init(
        id: String,
        info: ProvisioningProfileInfo,
        importedAt: Date = Date(),
        rawFileRelativePath: String
    ) {
        self.id = id
        self.info = info
        self.importedAt = importedAt
        self.rawFileRelativePath = rawFileRelativePath
    }
}

/// Persists raw `.mobileprovision` CMS DER envelopes verbatim via `AtomicFileStore`
/// (`Profiles/index.json` + `Profiles/Raw/<uuid>.mobileprovision`) without ever re-serializing XML.
public actor ProvisioningProfileStore {
    private static let indexRelativePath = "Profiles/index.json"
    private static let rawDirectoryPrefix = "Profiles/Raw"

    private let fileStore: AtomicFileStore?
    private var profilesByID: [String: StoredProvisioningProfile] = [:]
    private var inMemoryRawDataByID: [String: Data] = [:]
    private var certSHA1ByProfileID: [String: Set<String>] = [:]

    public init(fileStore: AtomicFileStore? = nil) {
        self.fileStore = fileStore
    }

    @discardableResult
    public func loadPersistedProfiles() async throws -> [StoredProvisioningProfile] {
        guard let fileStore else {
            return allProfiles()
        }
        let result = try await fileStore.load([StoredProvisioningProfile].self, from: Self.indexRelativePath)
        let loaded = result.value ?? []
        var nextMap: [String: StoredProvisioningProfile] = [:]
        var nextSHA1: [String: Set<String>] = [:]
        for record in loaded {
            nextMap[record.id] = record
            if let raw = try? await fileStore.loadRawData(from: record.rawFileRelativePath) {
                nextSHA1[record.id] = Self.extractCertificateSHA1HexSet(from: raw)
            }
        }
        profilesByID = nextMap
        certSHA1ByProfileID = nextSHA1
        return allProfiles()
    }

    public func importProfile(
        data: Data,
        importedAt: Date = Date()
    ) async throws -> StoredProvisioningProfile {
        guard !data.isEmpty else {
            throw VelaError.credentialInvalid(
                stage: "profile_import",
                summary: "The provisioning profile file is empty.",
                code: "PROFILE_EMPTY"
            )
        }
        let rawBytes = Data(data)
        let info = try ProvisioningProfileReader.parse(profileData: rawBytes)
        let safeStem = SafePath.sanitizeDisplayFilename(
            info.uuid,
            fallback: String(info.profileDigestSHA256.prefix(16))
        )
        let rawRelativePath = "\(Self.rawDirectoryPrefix)/\(safeStem).mobileprovision"

        if let fileStore {
            try await fileStore.saveRawData(rawBytes, to: rawRelativePath)
        } else {
            inMemoryRawDataByID[info.uuid] = rawBytes
        }

        let record = StoredProvisioningProfile(
            id: info.uuid,
            info: info,
            importedAt: importedAt,
            rawFileRelativePath: rawRelativePath
        )

        var indexToPersist = profilesByID
        indexToPersist[record.id] = record
        if let fileStore {
            try await fileStore.save(Self.sortedProfiles(indexToPersist.values), to: Self.indexRelativePath)
        }

        profilesByID[record.id] = record
        certSHA1ByProfileID[record.id] = Self.extractCertificateSHA1HexSet(from: rawBytes)
        if let fileStore, Set(profilesByID.keys) != Set(indexToPersist.keys) {
            try await fileStore.save(Self.sortedProfiles(profilesByID.values), to: Self.indexRelativePath)
        }
        return record
    }

    public func allProfiles() -> [StoredProvisioningProfile] {
        Self.sortedProfiles(profilesByID.values)
    }

    public func rawProfileData(forID id: String) async throws -> Data {
        guard let record = profilesByID[id] else {
            throw VelaError.credentialMissing(
                stage: "profile_load",
                summary: "Provisioning profile '\(id)' was not found.",
                action: "Import a matching .mobileprovision profile and try again.",
                code: "PROFILE_NOT_FOUND"
            )
        }
        if let fileStore {
            guard let raw = try await fileStore.loadRawData(from: record.rawFileRelativePath), !raw.isEmpty else {
                throw VelaError.credentialMissing(
                    stage: "profile_load",
                    summary: "Raw bytes for provisioning profile '\(record.info.name)' are missing on disk.",
                    action: "Re-import the .mobileprovision file.",
                    code: "PROFILE_RAW_DATA_MISSING"
                )
            }
            return raw
        }
        guard let raw = inMemoryRawDataByID[id], !raw.isEmpty else {
            throw VelaError.credentialMissing(
                stage: "profile_load",
                summary: "Raw bytes for provisioning profile '\(record.info.name)' are unavailable.",
                action: "Re-import the .mobileprovision file.",
                code: "PROFILE_RAW_DATA_MISSING"
            )
        }
        return raw
    }

    public func removeProfile(id: String) async throws {
        guard let existing = profilesByID.removeValue(forKey: id) else { return }
        inMemoryRawDataByID.removeValue(forKey: id)
        certSHA1ByProfileID.removeValue(forKey: id)
        if let fileStore {
            _ = await fileStore.removeDisposableFile(at: existing.rawFileRelativePath, preservedPreviousGoodFile: true)
            try await fileStore.save(Self.sortedProfiles(profilesByID.values), to: Self.indexRelativePath)
        }
    }

    /// Selects the best non-expired matching profile for `bundleID`:
    /// exact bundle ID beats scoped wildcard which beats `*`; filters by team ID and certificate SHA-1/SHA-256.
    public func bestMatchingProfile(
        forBundleID bundleID: String,
        certificateFingerprintSHA256: String?,
        teamID: String?,
        now: Date = Date()
    ) -> StoredProvisioningProfile? {
        let normalizedCert = certificateFingerprintSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let normalizedTeam = teamID?.trimmingCharacters(in: .whitespacesAndNewlines)

        let candidates = profilesByID.values.compactMap { profile -> RankedProfile? in
            guard !profile.info.isExpired(at: now),
                  profile.info.authorizesBundleIdentifier(bundleID) else {
                return nil
            }
            if let team = normalizedTeam, !team.isEmpty {
                let declaredTeams = profile.info.teamIdentifiers
                let primary = profile.info.primaryTeamID
                if !declaredTeams.isEmpty || primary != nil {
                    guard declaredTeams.contains(team) || primary == team else { return nil }
                }
            }
            var certExplicitMatch = false
            if let certFP = normalizedCert, !certFP.isEmpty {
                let sha256List = profile.info.developerCertificateFingerprints
                let sha1Set = certSHA1ByProfileID[profile.id] ?? []
                if !sha256List.isEmpty || !sha1Set.isEmpty {
                    let matchesSHA256 = profile.info.authorizesCertificate(fingerprintSHA256: certFP)
                    let matchesSHA1 = sha1Set.contains(certFP)
                    guard matchesSHA256 || matchesSHA1 else { return nil }
                    certExplicitMatch = true
                }
            }

            let specificity = Self.patternSpecificity(for: profile.info, bundleID: bundleID)
            return RankedProfile(
                profile: profile,
                tier: specificity.tier,
                staticPrefixLength: specificity.prefixLength,
                certExplicitMatch: certExplicitMatch
            )
        }

        return candidates.sorted(by: Self.ranksHigher).first?.profile
    }

    private struct RankedProfile {
        let profile: StoredProvisioningProfile
        let tier: Int
        let staticPrefixLength: Int
        let certExplicitMatch: Bool
    }

    private static func ranksHigher(_ lhs: RankedProfile, _ rhs: RankedProfile) -> Bool {
        if lhs.tier != rhs.tier { return lhs.tier > rhs.tier }
        if lhs.staticPrefixLength != rhs.staticPrefixLength { return lhs.staticPrefixLength > rhs.staticPrefixLength }
        if lhs.certExplicitMatch != rhs.certExplicitMatch { return lhs.certExplicitMatch }
        if lhs.profile.info.expirationDate != rhs.profile.info.expirationDate {
            return lhs.profile.info.expirationDate > rhs.profile.info.expirationDate
        }
        if lhs.profile.importedAt != rhs.profile.importedAt {
            return lhs.profile.importedAt > rhs.profile.importedAt
        }
        return lhs.profile.id < rhs.profile.id
    }

    private static func patternSpecificity(
        for info: ProvisioningProfileInfo,
        bundleID: String
    ) -> (tier: Int, prefixLength: Int) {
        guard let appID = info.entitlements.applicationIdentifier,
              let split = EntitlementSemantics.splitApplicationIdentifier(appID) else {
            return (0, 0)
        }
        let pattern = split.bundleIdentifier
        if pattern == bundleID && !pattern.contains("*") {
            return (3, pattern.utf8.count)
        }
        if pattern == "*" {
            return (1, 0)
        }
        if pattern.hasSuffix("*") {
            return (2, pattern.dropLast().utf8.count)
        }
        return (2, pattern.utf8.count)
    }

    private static func sortedProfiles<S: Sequence>(_ items: S) -> [StoredProvisioningProfile]
    where S.Element == StoredProvisioningProfile {
        items.sorted { lhs, rhs in
            if lhs.info.name != rhs.info.name { return lhs.info.name < rhs.info.name }
            return lhs.id < rhs.id
        }
    }

    private static func extractCertificateSHA1HexSet(from cmsData: Data) -> Set<String> {
        let closeMarker = Data("</plist>".utf8)
        guard let closeRange = cmsData.range(of: closeMarker) else { return [] }
        let prefix = cmsData[cmsData.startIndex..<closeRange.lowerBound]
        let startIndex: Data.Index
        if let xmlRange = prefix.range(of: Data("<?xml".utf8)) {
            startIndex = xmlRange.lowerBound
        } else if let plistRange = prefix.range(of: Data("<plist".utf8)) {
            startIndex = plistRange.lowerBound
        } else {
            return []
        }
        let xmlData = Data(cmsData[startIndex..<closeRange.upperBound])
        guard let obj = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil),
              let dict = obj as? [String: Any],
              let certs = dict["DeveloperCertificates"] as? [Data] else {
            return []
        }
        return Set(certs.map { der in
            Insecure.SHA1.hash(data: der).map { String(format: "%02X", $0) }.joined()
        })
    }
}
