import CryptoKit
import Foundation
import VelaCore

public enum ProvisioningProfileKind: String, Sendable, Codable, Hashable, CaseIterable {
    case development
    case adHoc
    case appStore
    case enterprise
    case unknown
}

public struct ProvisioningProfileInfo: Sendable, Codable, Hashable {
    public let uuid: String
    public let name: String
    public let appIDName: String
    public let teamIdentifiers: [String]
    public let teamName: String?
    public let applicationIdentifierPrefix: [String]
    public let creationDate: Date
    public let expirationDate: Date
    public let provisionedDevices: [String]
    public let provisionsAllDevices: Bool
    public let entitlements: EntitlementSet
    public let developerCertificateFingerprints: [String]
    public let profileDigestSHA256: String
    public let kind: ProvisioningProfileKind

    public init(
        uuid: String,
        name: String,
        appIDName: String,
        teamIdentifiers: [String],
        teamName: String? = nil,
        applicationIdentifierPrefix: [String],
        creationDate: Date,
        expirationDate: Date,
        provisionedDevices: [String] = [],
        provisionsAllDevices: Bool = false,
        entitlements: EntitlementSet,
        developerCertificateFingerprints: [String] = [],
        profileDigestSHA256: String,
        kind: ProvisioningProfileKind
    ) {
        self.uuid = uuid
        self.name = name
        self.appIDName = appIDName
        self.teamIdentifiers = teamIdentifiers
        self.teamName = teamName
        self.applicationIdentifierPrefix = applicationIdentifierPrefix
        self.creationDate = creationDate
        self.expirationDate = expirationDate
        self.provisionedDevices = provisionedDevices
        self.provisionsAllDevices = provisionsAllDevices
        self.entitlements = entitlements
        self.developerCertificateFingerprints = developerCertificateFingerprints
        self.profileDigestSHA256 = profileDigestSHA256
        self.kind = kind
    }

    public var primaryTeamID: String? {
        teamIdentifiers.first ?? entitlements.teamIdentifier
    }

    public var primaryAppIDPrefix: String? {
        if let prefix = applicationIdentifierPrefix.first, !prefix.isEmpty {
            return prefix
        }
        return entitlements.applicationIdentifier.flatMap {
            EntitlementSemantics.splitApplicationIdentifier($0)?.prefix
        }
    }

    public func isExpired(at date: Date = Date()) -> Bool {
        date >= expirationDate
    }

    public func authorizesCertificate(fingerprintSHA256: String) -> Bool {
        let normalized = fingerprintSHA256.uppercased()
        return developerCertificateFingerprints.contains { $0.uppercased() == normalized }
    }

    public func authorizesDevice(udid: String) -> Bool {
        if provisionsAllDevices || kind == .appStore {
            return true
        }
        return provisionedDevices.contains { $0.caseInsensitiveCompare(udid) == .orderedSame }
    }

    public func authorizesBundleIdentifier(_ bundleIdentifier: String) -> Bool {
        guard let authorizedAppID = entitlements.applicationIdentifier,
              let split = EntitlementSemantics.splitApplicationIdentifier(authorizedAppID) else {
            return false
        }
        return EntitlementSemantics.matchesWildcardPattern(
            pattern: split.bundleIdentifier,
            candidate: bundleIdentifier
        )
    }
}

/// Pure-Swift `.mobileprovision` CMS envelope reader extracting the signed XML plist
/// and classifying development, ad-hoc, enterprise, and App Store profiles per Apple TN3125.
public enum ProvisioningProfileReader: Sendable {
    private static let plistOpenBytes = Data("<plist".utf8)
    private static let xmlHeaderBytes = Data("<?xml".utf8)
    private static let plistCloseBytes = Data("</plist>".utf8)

    public static func parse(profileData: Data) throws -> ProvisioningProfileInfo {
        let normalized = Data(profileData)
        let profileDigest = SHA256.hash(data: normalized).map { String(format: "%02x", $0) }.joined()

        let xmlData = try extractEmbeddedPlistData(from: normalized)
        guard let plistObject = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil),
              let dict = plistObject as? [String: Any] else {
            throw VelaError.credentialInvalid(
                stage: "profile_parse",
                summary: "The provisioning profile XML payload could not be decoded.",
                code: "PROFILE_INVALID_PLIST"
            )
        }

        guard let uuid = dict["UUID"] as? String, !uuid.isEmpty,
              let name = dict["Name"] as? String,
              let creationDate = dict["CreationDate"] as? Date,
              let expirationDate = dict["ExpirationDate"] as? Date,
              let rawEntitlements = dict["Entitlements"] as? [String: Any] else {
            throw VelaError.credentialInvalid(
                stage: "profile_parse",
                summary: "Provisioning profile is missing required metadata (UUID, Name, dates, or Entitlements).",
                code: "PROFILE_INCOMPLETE"
            )
        }

        let appIDName = (dict["AppIDName"] as? String) ?? name
        let teamIDs = (dict["TeamIdentifier"] as? [String]) ?? []
        let teamName = dict["TeamName"] as? String
        let appIDPrefixes = (dict["ApplicationIdentifierPrefix"] as? [String]) ?? []
        let devices = (dict["ProvisionedDevices"] as? [String]) ?? []
        let allDevices = (dict["ProvisionsAllDevices"] as? Bool) ?? false
        let entitlements = EntitlementSet(propertyListDictionary: rawEntitlements)

        let rawCerts = (dict["DeveloperCertificates"] as? [Data]) ?? []
        let certFingerprints = rawCerts.map { X509CertificateParser.sha256Hex($0) }

        let kind = classifyProfileKind(
            provisionsAllDevices: allDevices,
            provisionedDevices: devices,
            getTaskAllow: entitlements.getTaskAllow
        )

        return ProvisioningProfileInfo(
            uuid: uuid,
            name: name,
            appIDName: appIDName,
            teamIdentifiers: teamIDs,
            teamName: teamName,
            applicationIdentifierPrefix: appIDPrefixes,
            creationDate: creationDate,
            expirationDate: expirationDate,
            provisionedDevices: devices,
            provisionsAllDevices: allDevices,
            entitlements: entitlements,
            developerCertificateFingerprints: certFingerprints,
            profileDigestSHA256: profileDigest,
            kind: kind
        )
    }

    public static func classifyProfileKind(
        provisionsAllDevices: Bool,
        provisionedDevices: [String],
        getTaskAllow: Bool?
    ) -> ProvisioningProfileKind {
        if provisionsAllDevices {
            return .enterprise
        }
        if !provisionedDevices.isEmpty {
            return getTaskAllow == true ? .development : .adHoc
        }
        if getTaskAllow == true {
            return .development
        }
        return .appStore
    }

    private static func extractEmbeddedPlistData(from cmsData: Data) throws -> Data {
        guard let closeRange = cmsData.range(of: plistCloseBytes) else {
            throw VelaError.credentialInvalid(
                stage: "profile_parse",
                summary: "Provisioning profile does not contain an embedded property list.",
                code: "PROFILE_MISSING_PLIST"
            )
        }

        let searchPrefix = cmsData[cmsData.startIndex..<closeRange.lowerBound]
        let startIndex: Data.Index
        if let xmlRange = searchPrefix.range(of: xmlHeaderBytes) {
            startIndex = xmlRange.lowerBound
        } else if let plistRange = searchPrefix.range(of: plistOpenBytes) {
            startIndex = plistRange.lowerBound
        } else {
            throw VelaError.credentialInvalid(
                stage: "profile_parse",
                summary: "Provisioning profile XML start marker was not found.",
                code: "PROFILE_MISSING_XML_START"
            )
        }

        return Data(cmsData[startIndex..<closeRange.upperBound])
    }
}
