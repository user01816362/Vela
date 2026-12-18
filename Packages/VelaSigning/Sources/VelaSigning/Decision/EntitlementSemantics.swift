import Foundation

public enum CapabilityLayer: String, Sendable, Codable, Hashable, CaseIterable {
    case requested
    case authorizedProfile
    case signedExecutable
    case deviceObserved
}

public enum EntitlementValue: Sendable, Codable, Hashable {
    case bool(Bool)
    case string(String)
    case stringArray([String])
}

public struct EntitlementSet: Sendable, Codable, Hashable {
    public var values: [String: EntitlementValue]

    public init(values: [String: EntitlementValue] = [:]) {
        self.values = values
    }

    public init(propertyListDictionary dictionary: [String: Any]) {
        var parsed: [String: EntitlementValue] = [:]
        for (key, rawValue) in dictionary {
            if let boolNumber = rawValue as? NSNumber,
               CFGetTypeID(boolNumber) == CFBooleanGetTypeID() {
                parsed[key] = .bool(boolNumber.boolValue)
            } else if let str = rawValue as? String {
                parsed[key] = .string(str)
            } else if let arr = rawValue as? [String] {
                parsed[key] = .stringArray(arr)
            }
        }
        self.values = parsed
    }

    public func boolValue(for key: String) -> Bool? {
        if case .bool(let value) = values[key] {
            return value
        }
        return nil
    }

    public func stringValue(for key: String) -> String? {
        if case .string(let value) = values[key] {
            return value
        }
        return nil
    }

    public func stringArray(for key: String) -> [String] {
        if case .stringArray(let list) = values[key] {
            return list
        }
        return []
    }

    public var getTaskAllow: Bool? {
        boolValue(for: "get-task-allow")
    }

    public var applicationIdentifier: String? {
        stringValue(for: "application-identifier")
    }

    public var teamIdentifier: String? {
        stringValue(for: "com.apple.developer.team-identifier")
    }

    public var appGroups: [String] {
        stringArray(for: "com.apple.security.application-groups")
    }

    public var keychainAccessGroups: [String] {
        stringArray(for: "keychain-access-groups")
    }
}

public struct EntitlementMismatch: Sendable, Codable, Hashable {
    public let key: String
    public let requestedDescription: String
    public let authorizedDescription: String
    public let reason: String

    public init(
        key: String,
        requestedDescription: String,
        authorizedDescription: String,
        reason: String
    ) {
        self.key = key
        self.requestedDescription = requestedDescription
        self.authorizedDescription = authorizedDescription
        self.reason = reason
    }
}

public struct SplitApplicationIdentifier: Sendable, Codable, Hashable {
    public let prefix: String
    public let bundleIdentifier: String

    public init(prefix: String, bundleIdentifier: String) {
        self.prefix = prefix
        self.bundleIdentifier = bundleIdentifier
    }
}

/// Semantic entitlement evaluation including wildcard matching, separate App ID prefix vs Team ID checks
/// (Apple TN2311 / TN2415 / JITLess.md), shared group intersection, and macOS-only entitlement exclusion.
public enum EntitlementSemantics: Sendable {
    /// macOS-only entitlements that must never be required or included in iOS / iPadOS 27 targets.
    public static let unsupportedMobileEntitlements: Set<String> = [
        "com.apple.security.cs.allow-jit",
        "com.apple.security.cs.disable-library-validation",
        "com.apple.security.cs.allow-unsigned-executable-memory",
    ]

    public static func isUnsupportedMobileEntitlement(_ key: String) -> Bool {
        unsupportedMobileEntitlements.contains(key)
    }

    /// Splits an application-identifier (e.g. `ABCDE12345.app.vela.reader`) on its first dot
    /// rather than blindly dropping 11 characters, allowing separate App ID prefix vs Team ID validation.
    public static func splitApplicationIdentifier(_ appIdentifier: String) -> SplitApplicationIdentifier? {
        guard let dotIndex = appIdentifier.firstIndex(of: "."),
              dotIndex > appIdentifier.startIndex else {
            return nil
        }
        let prefix = String(appIdentifier[..<dotIndex])
        let bundleStart = appIdentifier.index(after: dotIndex)
        guard bundleStart < appIdentifier.endIndex else {
            return nil
        }
        let bundleID = String(appIdentifier[bundleStart...])
        return SplitApplicationIdentifier(prefix: prefix, bundleIdentifier: bundleID)
    }

    /// Matches Apple provisioning wildcard patterns (`*` or `TEAMID.*` or `TEAMID.com.example.*`).
    public static func matchesWildcardPattern(pattern: String, candidate: String) -> Bool {
        if pattern == "*" {
            return true
        }
        if pattern.hasSuffix("*") {
            let prefix = String(pattern.dropLast())
            return candidate.hasPrefix(prefix)
        }
        return pattern == candidate
    }

    public static func sharedAppGroups(host: [String], extensionGroups: [String]) -> [String] {
        let hostSet = Set(host)
        return extensionGroups.filter { hostSet.contains($0) }.sorted()
    }

    /// Checks whether every entitlement in `requested` is semantically authorized by `profile`.
    public static func validateAuthorization(
        requested: EntitlementSet,
        authorizedBy profile: EntitlementSet
    ) -> [EntitlementMismatch] {
        var mismatches: [EntitlementMismatch] = []

        for key in requested.values.keys.sorted() {
            guard let requestedValue = requested.values[key] else { continue }

            if isUnsupportedMobileEntitlement(key) {
                mismatches.append(EntitlementMismatch(
                    key: key,
                    requestedDescription: describe(requestedValue),
                    authorizedDescription: "unsupported on iOS/iPadOS",
                    reason: "This entitlement is macOS-only and excluded from iPhone and iPad builds."
                ))
                continue
            }

            guard let authorizedValue = profile.values[key] else {
                // `get-task-allow == false` is permitted even if omitted from profile.
                if key == "get-task-allow", case .bool(false) = requestedValue {
                    continue
                }
                mismatches.append(EntitlementMismatch(
                    key: key,
                    requestedDescription: describe(requestedValue),
                    authorizedDescription: "absent",
                    reason: "The provisioning profile does not authorize '\(key)'."
                ))
                continue
            }

            switch (requestedValue, authorizedValue) {
            case (.bool(let req), .bool(let auth)):
                if req && !auth {
                    mismatches.append(EntitlementMismatch(
                        key: key,
                        requestedDescription: "true",
                        authorizedDescription: "false",
                        reason: "The provisioning profile sets '\(key)' to false."
                    ))
                }
            case (.string(let req), .string(let auth)):
                if !matchesWildcardPattern(pattern: auth, candidate: req) {
                    mismatches.append(EntitlementMismatch(
                        key: key,
                        requestedDescription: req,
                        authorizedDescription: auth,
                        reason: "Requested value '\(req)' does not match profile pattern '\(auth)'."
                    ))
                }
            case (.stringArray(let reqList), .stringArray(let authPatterns)):
                let unauthorized = reqList.filter { candidate in
                    !authPatterns.contains { pattern in
                        matchesWildcardPattern(pattern: pattern, candidate: candidate)
                    }
                }
                if !unauthorized.isEmpty {
                    mismatches.append(EntitlementMismatch(
                        key: key,
                        requestedDescription: unauthorized.joined(separator: ", "),
                        authorizedDescription: authPatterns.joined(separator: ", "),
                        reason: "Profile does not authorize \(unauthorized.count) requested value(s) for '\(key)'."
                    ))
                }
            default:
                mismatches.append(EntitlementMismatch(
                    key: key,
                    requestedDescription: describe(requestedValue),
                    authorizedDescription: describe(authorizedValue),
                    reason: "Entitlement value type mismatch for '\(key)'."
                ))
            }
        }

        return mismatches
    }

    private static func describe(_ value: EntitlementValue) -> String {
        switch value {
        case .bool(let flag): return flag ? "true" : "false"
        case .string(let text): return text
        case .stringArray(let items): return items.joined(separator: ", ")
        }
    }
}
