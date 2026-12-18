import Foundation
import VelaCore

public struct RebasedEntitlements: Sendable, Equatable {
    public let xmlData: Data
    public let derData: Data
    public let resolvedApplicationIdentifier: String

    public init(xmlData: Data, derData: Data, resolvedApplicationIdentifier: String) {
        self.xmlData = xmlData
        self.derData = derData
        self.resolvedApplicationIdentifier = resolvedApplicationIdentifier
    }
}

/// Parses full entitlement dictionaries from raw `.mobileprovision` CMS payloads,
/// rebases identifiers and access groups for a target bundle ID, strips unsupported keys,
/// and emits canonical XML + CoreEntitlements v1 DER entitlements.
public enum EntitlementRebaser: Sendable {
    private static let plistOpenBytes = Data("<plist".utf8)
    private static let xmlHeaderBytes = Data("<?xml".utf8)
    private static let plistCloseBytes = Data("</plist>".utf8)

    public static func extractProfilePlistDictionary(fromMobileProvisionData profileData: Data) throws -> [String: Any] {
        let normalized = Data(profileData)
        guard let closeRange = normalized.range(of: plistCloseBytes) else {
            throw VelaError.credentialInvalid(
                stage: "entitlement_rebase",
                summary: "Provisioning profile does not contain an embedded property list.",
                code: "REBASE_PROFILE_MISSING_PLIST"
            )
        }
        let prefix = normalized[normalized.startIndex..<closeRange.lowerBound]
        let startIndex: Data.Index
        if let xmlRange = prefix.range(of: xmlHeaderBytes) {
            startIndex = xmlRange.lowerBound
        } else if let plistRange = prefix.range(of: plistOpenBytes) {
            startIndex = plistRange.lowerBound
        } else {
            throw VelaError.credentialInvalid(
                stage: "entitlement_rebase",
                summary: "Provisioning profile XML start marker was not found.",
                code: "REBASE_PROFILE_MISSING_XML_START"
            )
        }
        let xmlData = Data(normalized[startIndex..<closeRange.upperBound])
        guard let obj = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            throw VelaError.credentialInvalid(
                stage: "entitlement_rebase",
                summary: "Provisioning profile XML payload could not be decoded.",
                code: "REBASE_PROFILE_INVALID_PLIST"
            )
        }
        return dict
    }

    public static func extractRawEntitlementsDictionary(fromMobileProvisionData profileData: Data) throws -> [String: Any] {
        let root = try extractProfilePlistDictionary(fromMobileProvisionData: profileData)
        guard let entitlements = root["Entitlements"] as? [String: Any] else {
            throw VelaError.credentialInvalid(
                stage: "entitlement_rebase",
                summary: "Provisioning profile is missing an Entitlements dictionary.",
                code: "REBASE_PROFILE_MISSING_ENTITLEMENTS"
            )
        }
        return entitlements
    }

    public static func rebase(
        mobileProvisionData: Data,
        mappedBundleID: String,
        existingExecutableEntitlements: [String: Any]? = nil,
        teamIDOverride: String? = nil
    ) throws -> RebasedEntitlements {
        let root = try extractProfilePlistDictionary(fromMobileProvisionData: mobileProvisionData)
        guard let profileEntitlements = root["Entitlements"] as? [String: Any] else {
            throw VelaError.credentialInvalid(
                stage: "entitlement_rebase",
                summary: "Provisioning profile is missing an Entitlements dictionary.",
                code: "REBASE_PROFILE_MISSING_ENTITLEMENTS"
            )
        }
        let appIDPrefix = (root["ApplicationIdentifierPrefix"] as? [String])?.first
        let profileTeamID = (root["TeamIdentifier"] as? [String])?.first
        return try rebase(
            profileEntitlements: profileEntitlements,
            appIDPrefix: appIDPrefix,
            teamID: teamIDOverride ?? profileTeamID,
            mappedBundleID: mappedBundleID,
            existingExecutableEntitlements: existingExecutableEntitlements
        )
    }

    public static func rebase(
        profileEntitlements: [String: Any],
        appIDPrefix: String?,
        teamID: String?,
        mappedBundleID: String,
        existingExecutableEntitlements: [String: Any]? = nil
    ) throws -> RebasedEntitlements {
        let trimmedBundleID = mappedBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBundleID.isEmpty else {
            throw VelaError.credentialInvalid(
                stage: "entitlement_rebase",
                summary: "Target bundle identifier cannot be empty when rebasing entitlements.",
                code: "REBASE_EMPTY_BUNDLE_ID"
            )
        }

        let profileAppID = profileEntitlements["application-identifier"] as? String
        let splitProfileAppID = profileAppID.flatMap(EntitlementSemantics.splitApplicationIdentifier)
        let resolvedPrefix = nonEmpty(appIDPrefix)
            ?? splitProfileAppID?.prefix
            ?? nonEmpty(teamID)
            ?? nonEmpty(profileEntitlements["com.apple.developer.team-identifier"] as? String)
        let resolvedTeamID = nonEmpty(teamID)
            ?? nonEmpty(profileEntitlements["com.apple.developer.team-identifier"] as? String)
            ?? resolvedPrefix

        let resolvedAppID: String
        if let prefix = resolvedPrefix {
            resolvedAppID = "\(prefix).\(trimmedBundleID)"
        } else if let existingAppID = profileAppID, !existingAppID.contains("*") {
            resolvedAppID = existingAppID
        } else {
            resolvedAppID = trimmedBundleID
        }

        var rebased: [String: Any] = [:]
        for (key, value) in profileEntitlements {
            if isUnsupportedDesktopKey(key) {
                continue
            }
            rebased[key] = value
        }

        rebased["application-identifier"] = resolvedAppID
        if let resolvedTeamID {
            rebased["com.apple.developer.team-identifier"] = resolvedTeamID
        }

        if let profileGroups = profileEntitlements["com.apple.security.application-groups"] as? [String] {
            if let existingGroups = existingExecutableEntitlements?["com.apple.security.application-groups"] as? [String] {
                let authorized = existingGroups.filter { candidate in
                    profileGroups.contains { EntitlementSemantics.matchesWildcardPattern(pattern: $0, candidate: candidate) }
                }
                if authorized.isEmpty {
                    rebased.removeValue(forKey: "com.apple.security.application-groups")
                } else {
                    rebased["com.apple.security.application-groups"] = deduplicated(authorized)
                }
            } else if !profileGroups.isEmpty {
                rebased["com.apple.security.application-groups"] = deduplicated(profileGroups)
            }
        } else {
            rebased.removeValue(forKey: "com.apple.security.application-groups")
        }

        if let profileKAG = profileEntitlements["keychain-access-groups"] as? [String] {
            let resolvedKAG = resolveKeychainAccessGroups(
                profilePatterns: profileKAG,
                existingGroups: existingExecutableEntitlements?["keychain-access-groups"] as? [String],
                appIDPrefix: resolvedPrefix,
                resolvedApplicationIdentifier: resolvedAppID
            )
            if resolvedKAG.isEmpty {
                rebased.removeValue(forKey: "keychain-access-groups")
            } else {
                rebased["keychain-access-groups"] = resolvedKAG
            }
        } else {
            rebased.removeValue(forKey: "keychain-access-groups")
        }

        if let existing = existingExecutableEntitlements {
            for key in existing.keys where key.hasPrefix("com.apple.private.") && profileEntitlements[key] == nil {
                rebased.removeValue(forKey: key)
            }
        }

        return try serialize(entitlements: rebased, resolvedApplicationIdentifier: resolvedAppID)
    }

    public static func serialize(
        entitlements: [String: Any],
        resolvedApplicationIdentifier: String
    ) throws -> RebasedEntitlements {
        let xmlData = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        let derData = try CoreEntitlementsDEREncoder.encode(entitlements)
        return RebasedEntitlements(
            xmlData: xmlData,
            derData: derData,
            resolvedApplicationIdentifier: resolvedApplicationIdentifier
        )
    }

    private static func resolveKeychainAccessGroups(
        profilePatterns: [String],
        existingGroups: [String]?,
        appIDPrefix: String?,
        resolvedApplicationIdentifier: String
    ) -> [String] {
        if let existingGroups, !existingGroups.isEmpty {
            let rebasedCandidates = existingGroups.map { raw in
                rebaseGroupPrefix(raw, toPrefix: appIDPrefix)
            }
            let intersected = rebasedCandidates.filter { candidate in
                profilePatterns.contains { EntitlementSemantics.matchesWildcardPattern(pattern: $0, candidate: candidate) }
            }
            if !intersected.isEmpty {
                return deduplicated(intersected)
            }
        }

        let resolvedFromProfile: [String] = profilePatterns.map { pattern in
            let normalized = rebaseGroupPrefix(pattern, toPrefix: appIDPrefix)
            if normalized == "*" || normalized.hasSuffix(".*") {
                return resolvedApplicationIdentifier
            }
            return normalized
        }
        return deduplicated(resolvedFromProfile)
    }

    private static func rebaseGroupPrefix(_ group: String, toPrefix newPrefix: String?) -> String {
        guard let newPrefix, !newPrefix.isEmpty else { return group }
        if group.hasPrefix("$(AppIdentifierPrefix)") {
            let suffix = group.dropFirst("$(AppIdentifierPrefix)".count)
            let cleaned = suffix.hasPrefix(".") ? suffix.dropFirst() : suffix
            return "\(newPrefix).\(cleaned)"
        }
        if let split = EntitlementSemantics.splitApplicationIdentifier(group) {
            return "\(newPrefix).\(split.bundleIdentifier)"
        }
        return group
    }

    private static func isUnsupportedDesktopKey(_ key: String) -> Bool {
        EntitlementSemantics.isUnsupportedMobileEntitlement(key)
            || key.hasPrefix("com.apple.security.cs.")
            || key == "com.apple.security.app-sandbox"
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func deduplicated(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0).inserted }
    }
}
