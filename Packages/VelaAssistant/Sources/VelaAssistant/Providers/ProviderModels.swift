import CryptoKit
import Foundation
import VelaCore

public enum ExecutionLocation: Sendable, Codable, Hashable {
    case offlineDeterministic
    case appleOnDevice
    case optInCloud(host: String)

    public var isCloud: Bool {
        if case .optInCloud = self { return true }
        return false
    }

    public var displayLabel: String {
        switch self {
        case .offlineDeterministic: return "On this device (offline)"
        case .appleOnDevice: return "On this device (Apple Intelligence)"
        case .optInCloud(let host): return "Cloud (\(host))"
        }
    }
}

public enum ProviderInputKind: String, Sendable, Codable, Hashable, CaseIterable {
    case text, image, structuredDiagnostics
}

public enum CloudWireProtocol: String, Codable, Sendable, CaseIterable, Equatable, Hashable {
    case openAIResponses, anthropicMessages, googleGemini
}

public enum ReasoningEffortLevel: String, Sendable, Codable, Hashable, CaseIterable {
    case auto, low, medium, high, max
}

public struct ReasoningEffortOption: Sendable, Codable, Hashable {
    public let level: ReasoningEffortLevel
    public let displayName: String
    /// `nil` represents omitting the reasoning parameter (`.auto` default).
    public let wireValue: String?
    public let increasesLatencyOrCost: Bool

    public init(level: ReasoningEffortLevel, displayName: String, wireValue: String?, increasesLatencyOrCost: Bool) {
        self.level = level
        self.displayName = displayName
        self.wireValue = wireValue
        self.increasesLatencyOrCost = increasesLatencyOrCost
    }

    public var disclosureNote: String {
        increasesLatencyOrCost
            ? "Higher effort may increase response time and usage cost."
            : "Uses the provider's default effort setting."
    }

    public static let auto = ReasoningEffortOption(
        level: .auto, displayName: "Auto", wireValue: nil, increasesLatencyOrCost: false
    )

    /// Keeps only distinct verified wire settings so aliases such as `.high` and `.max`
    /// mapping to the same wire value (e.g. `"high"`) are never shown as separate choices.
    public static func deduplicatedVerifiedOptions(from rawOptions: [ReasoningEffortOption]) -> [ReasoningEffortOption] {
        var seenLevels: Set<ReasoningEffortLevel> = []
        var seenWireValues: Set<String> = []
        var sawAutoOmission = false
        var verified: [ReasoningEffortOption] = []

        for option in rawOptions {
            guard !seenLevels.contains(option.level) else { continue }
            if let wire = option.wireValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !wire.isEmpty {
                guard !seenWireValues.contains(wire) else { continue }
                seenWireValues.insert(wire)
            } else {
                guard !sawAutoOmission else { continue }
                sawAutoOmission = true
            }
            seenLevels.insert(option.level)
            verified.append(option)
        }
        return verified.isEmpty ? [.auto] : verified
    }
}

public struct EffortResolution: Sendable, Codable, Hashable {
    public let requested: ReasoningEffortLevel
    public let effective: ReasoningEffortOption
    public let didFallback: Bool
    public let notice: String?

    public init(requested: ReasoningEffortLevel, effective: ReasoningEffortOption, didFallback: Bool, notice: String? = nil) {
        self.requested = requested
        self.effective = effective
        self.didFallback = didFallback
        self.notice = notice
    }
}

public struct AssistantProviderDescriptor: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let displayName: String
    public let executionLocation: ExecutionLocation
    public let endpointURL: URL?
    public let wireProtocol: CloudWireProtocol?
    public let modelIdentifier: String
    public let region: String?
    public let apiVersion: String?
    public let supportedInputs: Set<ProviderInputKind>
    public let supportsStreaming: Bool
    public let supportsToolCalling: Bool
    public let supportsNativeCompaction: Bool
    public let contextWindowTokens: Int?
    public let supportedReasoningEfforts: [ReasoningEffortOption]
    public let retentionPolicySummary: String
    public let lastVerifiedDate: Date

    private static let cloudPresetsVerifiedDate = Date(timeIntervalSince1970: 1_775_001_600)

    public init(
        id: String,
        displayName: String,
        executionLocation: ExecutionLocation,
        endpointURL: URL? = nil,
        wireProtocol: CloudWireProtocol? = nil,
        modelIdentifier: String = "",
        region: String? = nil,
        apiVersion: String? = nil,
        supportedInputs: Set<ProviderInputKind> = [.text, .structuredDiagnostics],
        supportsStreaming: Bool = true,
        supportsToolCalling: Bool = false,
        supportsNativeCompaction: Bool = false,
        contextWindowTokens: Int? = nil,
        supportedReasoningEfforts: [ReasoningEffortOption] = [.auto],
        retentionPolicySummary: String,
        lastVerifiedDate: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.executionLocation = executionLocation
        self.endpointURL = endpointURL
        self.wireProtocol = wireProtocol
        self.modelIdentifier = modelIdentifier
        self.region = region
        self.apiVersion = apiVersion
        self.supportedInputs = supportedInputs
        self.supportsStreaming = supportsStreaming
        self.supportsToolCalling = supportsToolCalling
        self.supportsNativeCompaction = supportsNativeCompaction
        self.contextWindowTokens = contextWindowTokens
        self.supportedReasoningEfforts = ReasoningEffortOption.deduplicatedVerifiedOptions(from: supportedReasoningEfforts)
        self.retentionPolicySummary = retentionPolicySummary
        self.lastVerifiedDate = lastVerifiedDate
    }

    public var defaultReasoningEffort: ReasoningEffortOption {
        supportedReasoningEfforts.first(where: { $0.level == .auto })
            ?? supportedReasoningEfforts.first
            ?? .auto
    }

    public func resolveEffort(_ requested: ReasoningEffortLevel) -> EffortResolution {
        if let exact = supportedReasoningEfforts.first(where: { $0.level == requested }) {
            return EffortResolution(requested: requested, effective: exact, didFallback: false, notice: nil)
        }
        let fallback = defaultReasoningEffort
        return EffortResolution(
            requested: requested,
            effective: fallback,
            didFallback: true,
            notice: "Reasoning effort '\(requested.rawValue)' is not supported by \(displayName). Using '\(fallback.displayName)' instead."
        )
    }

    public static func offlineDeterministicPreset(verifiedDate: Date = Date()) -> AssistantProviderDescriptor {
        AssistantProviderDescriptor(
            id: "vela.offline.deterministic",
            displayName: "Offline Diagnostics",
            executionLocation: .offlineDeterministic,
            modelIdentifier: "deterministic-rules-v1",
            supportsStreaming: false,
            retentionPolicySummary: "Processed strictly on this device. No network transmission.",
            lastVerifiedDate: verifiedDate
        )
    }

    public static func appleOnDevicePreset(
        contextWindowTokens: Int? = 4_096,
        verifiedDate: Date = Date()
    ) -> AssistantProviderDescriptor {
        AssistantProviderDescriptor(
            id: "apple.foundationmodels.ondevice",
            displayName: "Apple On-Device",
            executionLocation: .appleOnDevice,
            modelIdentifier: "SystemLanguageModel.default",
            contextWindowTokens: contextWindowTokens,
            retentionPolicySummary: "Processed on device with Apple Intelligence. No external cloud upload.",
            lastVerifiedDate: verifiedDate
        )
    }

    private static func effort(
        _ level: ReasoningEffortLevel, _ name: String, _ wire: String, cost: Bool
    ) -> ReasoningEffortOption {
        ReasoningEffortOption(level: level, displayName: name, wireValue: wire, increasesLatencyOrCost: cost)
    }

    /// Three verified opt-in HTTPS cloud provider presets with explicit host pinning and deduplicated effort options.
    public static var verifiedCloudPresets: [AssistantProviderDescriptor] {
        [
            AssistantProviderDescriptor(
                id: "openai-responses",
                displayName: "OpenAI",
                executionLocation: .optInCloud(host: "api.openai.com"),
                endpointURL: URL(string: "https://api.openai.com/v1/responses"),
                wireProtocol: .openAIResponses,
                modelIdentifier: "gpt-4.1-mini",
                supportedReasoningEfforts: [.auto, effort(.low, "Low", "low", cost: false), effort(.medium, "Medium", "medium", cost: true), effort(.high, "High", "high", cost: true)],
                retentionPolicySummary: "Opt-in cloud via OpenAI API (api.openai.com). Subject to your OpenAI API retention policy; API inputs are not used to train models by default.",
                lastVerifiedDate: cloudPresetsVerifiedDate
            ),
            AssistantProviderDescriptor(
                id: "anthropic-messages",
                displayName: "Anthropic Claude",
                executionLocation: .optInCloud(host: "api.anthropic.com"),
                endpointURL: URL(string: "https://api.anthropic.com/v1/messages"),
                wireProtocol: .anthropicMessages,
                modelIdentifier: "claude-sonnet-4-5",
                apiVersion: "2023-06-01",
                supportedReasoningEfforts: [.auto, effort(.low, "Low", "low", cost: false), effort(.medium, "Medium", "medium", cost: true), effort(.high, "High", "high", cost: true), effort(.max, "Max", "max", cost: true)],
                retentionPolicySummary: "Opt-in cloud via Anthropic API (api.anthropic.com). Subject to Anthropic commercial API retention policy; API inputs are not used to train models by default.",
                lastVerifiedDate: cloudPresetsVerifiedDate
            ),
            AssistantProviderDescriptor(
                id: "google-gemini",
                displayName: "Google Gemini",
                executionLocation: .optInCloud(host: "generativelanguage.googleapis.com"),
                endpointURL: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse"),
                wireProtocol: .googleGemini,
                modelIdentifier: "gemini-2.5-flash",
                supportedReasoningEfforts: [.auto, effort(.low, "Low", "LOW", cost: false), effort(.medium, "Medium", "MEDIUM", cost: true), effort(.high, "High", "HIGH", cost: true)],
                retentionPolicySummary: "Opt-in cloud via Google Gemini API (generativelanguage.googleapis.com). Retention and training terms depend on your Google AI API billing tier.",
                lastVerifiedDate: cloudPresetsVerifiedDate
            ),
        ]
    }
}

public struct RedactedOutgoingPreview: Sendable, Codable, Hashable {
    public let providerID: String
    public let destinationHost: String
    public let accountScopeID: String?
    public let previewText: String
    public let previewSHA256: String
    public let attachmentCount: Int
    public let redactionCategories: [RedactionCategory]
    public let retentionPolicySummary: String

    public init(
        providerID: String, destinationHost: String, accountScopeID: String?,
        previewText: String, previewSHA256: String, attachmentCount: Int,
        redactionCategories: [RedactionCategory], retentionPolicySummary: String
    ) {
        self.providerID = providerID
        self.destinationHost = destinationHost
        self.accountScopeID = accountScopeID
        self.previewText = previewText
        self.previewSHA256 = previewSHA256
        self.attachmentCount = attachmentCount
        self.redactionCategories = redactionCategories
        self.retentionPolicySummary = retentionPolicySummary
    }

    public static func build(
        from context: OutgoingModelContext,
        provider: AssistantProviderDescriptor,
        destinationHost: String
    ) -> RedactedOutgoingPreview {
        var lines: [String] = [
            "Destination: \(destinationHost)",
            "Model: \(provider.modelIdentifier)",
            "Instructions: \(context.systemInstructions)",
        ]
        if let handoff = context.handoffSummary, !handoff.isEmpty {
            lines.append("Retained Facts:\n\(handoff)")
        }
        var attachmentTotal = 0
        for msg in context.messages {
            lines.append("[\(msg.role.rawValue)] \(msg.content)")
            attachmentTotal += msg.attachmentSummaries.count
            for summary in msg.attachmentSummaries {
                lines.append("  attachment: \(summary)")
            }
        }
        let joined = lines.joined(separator: "\n")
        let hash = SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
        return RedactedOutgoingPreview(
            providerID: provider.id, destinationHost: destinationHost.lowercased(),
            accountScopeID: context.accountScopeID, previewText: joined, previewSHA256: hash,
            attachmentCount: attachmentTotal, redactionCategories: context.redactionCategories,
            retentionPolicySummary: provider.retentionPolicySummary
        )
    }
}

public struct CloudTransmissionConsent: Sendable, Codable, Hashable {
    public let consentID: UUID
    public let providerID: String
    public let approvedHost: String
    public let accountScopeID: String?
    public let approvedPreviewHash: String
    public let includesAttachments: Bool
    public let grantedAt: Date

    public init(
        consentID: UUID = UUID(), providerID: String, approvedHost: String,
        accountScopeID: String?, approvedPreviewHash: String,
        includesAttachments: Bool, grantedAt: Date = Date()
    ) {
        self.consentID = consentID
        self.providerID = providerID
        self.approvedHost = approvedHost.lowercased()
        self.accountScopeID = accountScopeID
        self.approvedPreviewHash = approvedPreviewHash
        self.includesAttachments = includesAttachments
        self.grantedAt = grantedAt
    }

    public func satisfies(_ preview: RedactedOutgoingPreview) -> Bool {
        guard providerID == preview.providerID,
              approvedHost == preview.destinationHost.lowercased(),
              accountScopeID == preview.accountScopeID,
              approvedPreviewHash == preview.previewSHA256 else {
            return false
        }
        if preview.attachmentCount > 0 && !includesAttachments {
            return false
        }
        return true
    }
}
