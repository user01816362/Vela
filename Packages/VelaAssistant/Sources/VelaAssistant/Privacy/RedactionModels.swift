import Foundation
import VelaCore

public enum RedactionCategory: String, Sendable, Codable, Hashable, CaseIterable {
    case email
    case bearerToken
    case jwt
    case apiKey
    case pemBlock
    case pkcs12Blob
    case pairingRecord
    case filesystemPath
    case deviceUDID
    case querySecret
    case teamIdentifier
    case hiddenAppTitle
    case hiddenAppBundleID
    case customSecret
    case promptInjection
}

public struct HiddenAppRedactionEntry: Sendable, Codable, Hashable {
    public let displayName: String
    public let bundleIdentifier: String

    public init(displayName: String, bundleIdentifier: String) {
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
    }
}

public struct RedactionPolicy: Sendable, Codable, Hashable {
    public let hiddenApps: [HiddenAppRedactionEntry]
    public let customSecretTokens: [String]
    public let stripPromptInjectionSequences: Bool

    public init(
        hiddenApps: [HiddenAppRedactionEntry] = [],
        customSecretTokens: [String] = [],
        stripPromptInjectionSequences: Bool = true
    ) {
        self.hiddenApps = hiddenApps
        self.customSecretTokens = customSecretTokens
        self.stripPromptInjectionSequences = stripPromptInjectionSequences
    }

    public func merging(hiddenApps extraHidden: [HiddenAppRedactionEntry]) -> RedactionPolicy {
        var combined = hiddenApps
        for entry in extraHidden where !combined.contains(entry) {
            combined.append(entry)
        }
        return RedactionPolicy(
            hiddenApps: combined,
            customSecretTokens: customSecretTokens,
            stripPromptInjectionSequences: stripPromptInjectionSequences
        )
    }

    public static func fromApps(
        _ apps: [AppRecord],
        customSecretTokens: [String] = []
    ) -> RedactionPolicy {
        let hidden = apps
            .filter(\.isHidden)
            .map {
                HiddenAppRedactionEntry(
                    displayName: $0.displayName,
                    bundleIdentifier: $0.bundleIdentifier
                )
            }
        return RedactionPolicy(
            hiddenApps: hidden,
            customSecretTokens: customSecretTokens
        )
    }
}

public struct RedactionOutcome: Sendable, Codable, Hashable {
    public let redactedText: String
    public let appliedCategories: [RedactionCategory]
    public let replacementCount: Int

    public init(
        redactedText: String,
        appliedCategories: [RedactionCategory],
        replacementCount: Int
    ) {
        self.redactedText = redactedText
        self.appliedCategories = appliedCategories
        self.replacementCount = replacementCount
    }

    public var didRedact: Bool {
        replacementCount > 0
    }
}

public struct UntrustedMetadataEnvelope: Sendable, Codable, Hashable {
    public let sourceLabel: String
    public let sanitizedPayload: String
    public let wrappedText: String
    public let strippedInjectionAttempts: Int
    public let redactionCategories: [RedactionCategory]

    public init(
        sourceLabel: String,
        sanitizedPayload: String,
        wrappedText: String,
        strippedInjectionAttempts: Int,
        redactionCategories: [RedactionCategory]
    ) {
        self.sourceLabel = sourceLabel
        self.sanitizedPayload = sanitizedPayload
        self.wrappedText = wrappedText
        self.strippedInjectionAttempts = strippedInjectionAttempts
        self.redactionCategories = redactionCategories
    }
}
