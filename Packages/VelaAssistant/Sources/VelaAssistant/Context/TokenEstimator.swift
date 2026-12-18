import Foundation

public struct OmittedMessageRange: Sendable, Codable, Hashable {
    public let startIndex: Int
    public let endIndex: Int
    public let messageCount: Int
    public let reason: String
    public let retrievalLinkID: String

    public init(
        startIndex: Int,
        endIndex: Int,
        messageCount: Int,
        reason: String,
        retrievalLinkID: String
    ) {
        self.startIndex = startIndex
        self.endIndex = endIndex
        self.messageCount = messageCount
        self.reason = reason
        self.retrievalLinkID = retrievalLinkID
    }
}

/// Human-readable summary presented under "View retained context".
public struct RetainedContextSummary: Sendable, Codable, Hashable {
    public let currentGoal: String?
    public let retainedFacts: [String]
    public let retainedConstraints: [String]
    public let retainedCorrections: [String]
    public let unresolvedQuestions: [String]
    public let omittedMessageRanges: [OmittedMessageRange]
    public let substitutedLogReferences: [String]
    public let removedStaleDiagnosticCount: Int
    public let droppedAttachmentLabels: [String]
    public let readableOverview: String

    public init(
        currentGoal: String?,
        retainedFacts: [String],
        retainedConstraints: [String],
        retainedCorrections: [String],
        unresolvedQuestions: [String],
        omittedMessageRanges: [OmittedMessageRange],
        substitutedLogReferences: [String],
        removedStaleDiagnosticCount: Int,
        droppedAttachmentLabels: [String],
        readableOverview: String
    ) {
        self.currentGoal = currentGoal
        self.retainedFacts = retainedFacts
        self.retainedConstraints = retainedConstraints
        self.retainedCorrections = retainedCorrections
        self.unresolvedQuestions = unresolvedQuestions
        self.omittedMessageRanges = omittedMessageRanges
        self.substitutedLogReferences = substitutedLogReferences
        self.removedStaleDiagnosticCount = removedStaleDiagnosticCount
        self.droppedAttachmentLabels = droppedAttachmentLabels
        self.readableOverview = readableOverview
    }
}

public struct ContextUsageBreakdown: Sendable, Codable, Hashable {
    public let systemTokens: TokenEstimate
    public let toolSchemaTokens: TokenEstimate
    public let historyTokens: TokenEstimate
    public let attachmentTokens: TokenEstimate
    public let expectedToolResultTokens: TokenEstimate
    public let outputAllowanceTokens: TokenEstimate
    public let reasoningAllowanceTokens: TokenEstimate
    public let reasoningCountedInOutputLimit: Bool
    public let contextWindowLimit: Int?
    public let activeInputTotal: TokenEstimate
    public let effectiveTotalReserved: TokenEstimate
    public let remainingInputBudget: Int?
    public let usageStatusLabel: String

    public init(
        systemTokens: TokenEstimate,
        toolSchemaTokens: TokenEstimate,
        historyTokens: TokenEstimate,
        attachmentTokens: TokenEstimate,
        expectedToolResultTokens: TokenEstimate,
        outputAllowanceTokens: TokenEstimate,
        reasoningAllowanceTokens: TokenEstimate,
        reasoningCountedInOutputLimit: Bool,
        contextWindowLimit: Int?
    ) {
        self.systemTokens = systemTokens
        self.toolSchemaTokens = toolSchemaTokens
        self.historyTokens = historyTokens
        self.attachmentTokens = attachmentTokens
        self.expectedToolResultTokens = expectedToolResultTokens
        self.outputAllowanceTokens = outputAllowanceTokens
        self.reasoningAllowanceTokens = reasoningAllowanceTokens
        self.reasoningCountedInOutputLimit = reasoningCountedInOutputLimit
        self.contextWindowLimit = contextWindowLimit

        let isApprox = systemTokens.isEstimated
            || toolSchemaTokens.isEstimated
            || historyTokens.isEstimated
            || attachmentTokens.isEstimated
        let inputSum = systemTokens.value + toolSchemaTokens.value + historyTokens.value + attachmentTokens.value
        self.activeInputTotal = TokenEstimate(value: inputSum, isEstimated: isApprox)

        // Avoid double counting reasoning tokens when provider counts them inside output allowance.
        let incrementalReasoning = reasoningCountedInOutputLimit ? 0 : reasoningAllowanceTokens.value
        let reservedSum = inputSum + expectedToolResultTokens.value + outputAllowanceTokens.value + incrementalReasoning
        self.effectiveTotalReserved = TokenEstimate(value: reservedSum, isEstimated: isApprox)

        if let limit = contextWindowLimit {
            let overhead = expectedToolResultTokens.value + outputAllowanceTokens.value + incrementalReasoning
            self.remainingInputBudget = limit - overhead - inputSum
            let prefix = isApprox ? "Estimated " : ""
            self.usageStatusLabel = "\(prefix)\(inputSum) / \(limit) tokens"
        } else {
            self.remainingInputBudget = nil
            let prefix = isApprox ? "Estimated " : ""
            self.usageStatusLabel = "\(prefix)\(inputSum) tokens · Context limit unknown"
        }
    }
}

public struct OutgoingMessage: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public let role: TranscriptRole
    public let content: String
    public let toolCallID: String?
    public let toolName: String?
    public let attachmentSummaries: [String]
    public let attachmentTokenEstimate: Int
    public let isOpaqueProviderItem: Bool
    public let estimatedTokens: TokenEstimate

    public init(
        id: UUID,
        role: TranscriptRole,
        content: String,
        toolCallID: String? = nil,
        toolName: String? = nil,
        attachmentSummaries: [String] = [],
        attachmentTokenEstimate: Int = 0,
        isOpaqueProviderItem: Bool = false,
        estimatedTokens: TokenEstimate
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.attachmentSummaries = attachmentSummaries
        self.attachmentTokenEstimate = attachmentTokenEstimate
        self.isOpaqueProviderItem = isOpaqueProviderItem
        self.estimatedTokens = estimatedTokens
    }
}

/// Store 3: Temporary redacted filtered view built right before transmission.
public struct OutgoingModelContext: Sendable, Codable, Hashable {
    public let providerID: String
    public let accountScopeID: String?
    public let systemInstructions: String
    public let handoffSummary: String?
    public let messages: [OutgoingMessage]
    public let toolSchemaCount: Int
    public let retainedSummary: RetainedContextSummary
    public let usageBreakdown: ContextUsageBreakdown
    public let serializedByteCount: Int
    public let fitsBudget: Bool
    public let overflowRetryCount: Int
    public let requiresUserSelectionOrNewBranch: Bool
    public let redactionCategories: [RedactionCategory]

    public init(
        providerID: String,
        accountScopeID: String?,
        systemInstructions: String,
        handoffSummary: String?,
        messages: [OutgoingMessage],
        toolSchemaCount: Int,
        retainedSummary: RetainedContextSummary,
        usageBreakdown: ContextUsageBreakdown,
        serializedByteCount: Int,
        fitsBudget: Bool,
        overflowRetryCount: Int,
        requiresUserSelectionOrNewBranch: Bool,
        redactionCategories: [RedactionCategory]
    ) {
        self.providerID = providerID
        self.accountScopeID = accountScopeID
        self.systemInstructions = systemInstructions
        self.handoffSummary = handoffSummary
        self.messages = messages
        self.toolSchemaCount = toolSchemaCount
        self.retainedSummary = retainedSummary
        self.usageBreakdown = usageBreakdown
        self.serializedByteCount = serializedByteCount
        self.fitsBudget = fitsBudget
        self.overflowRetryCount = overflowRetryCount
        self.requiresUserSelectionOrNewBranch = requiresUserSelectionOrNewBranch
        self.redactionCategories = redactionCategories
    }
}

/// Script-aware token estimator accounting for Arabic's higher token density,
/// emoji, code punctuation, tile-based image attachments, and tool schemas.
public enum TokenEstimator: Sendable {
    public static func estimateText(_ text: String) -> TokenEstimate {
        guard !text.isEmpty else {
            return TokenEstimate(value: 0, isEstimated: true)
        }

        var weightedUnits: Double = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if isArabicScalar(v) {
                // Arabic subword tokenizers typically emit ~0.8–1.0 tokens per character,
                // much higher than naive Latin chars / 4.
                weightedUnits += 0.85
            } else if v >= 0x1F000 {
                weightedUnits += 1.5
            } else if isCJKScalar(v) {
                weightedUnits += 0.9
            } else if v > 0x7F {
                weightedUnits += 0.65
            } else if isCodeSymbolOrDigit(v) {
                weightedUnits += 0.45
            } else {
                weightedUnits += 0.27
            }
        }

        let tokenCount = max(1, Int(ceil(weightedUnits)))
        return TokenEstimate(value: tokenCount, isEstimated: true)
    }

    public static func estimateAttachment(_ attachment: ContextAttachment) -> TokenEstimate {
        switch attachment {
        case .image(_, _, let width, let height, let byteCount):
            let safeW = max(1, width)
            let safeH = max(1, height)
            let tilesX = max(1, (safeW + 511) / 512)
            let tilesY = max(1, (safeH + 511) / 512)
            let tileTokens = 85 + (170 * tilesX * tilesY)
            let sizeFloor = max(0, byteCount / 4096)
            return TokenEstimate(value: max(tileTokens, min(sizeFloor, 8_192)), isEstimated: true)
        case .logExcerpt(_, _, _, let content):
            return estimateText(content)
        case .fileMetadata(_, let label, _):
            return TokenEstimate(value: estimateText(label).value + 16, isEstimated: true)
        }
    }

    public static func estimateToolSchemas(_ schemas: [String]) -> TokenEstimate {
        guard !schemas.isEmpty else {
            return TokenEstimate(value: 0, isEstimated: true)
        }
        let sum = schemas.reduce(0) { acc, schema in
            acc + estimateText(schema).value + 24
        }
        return TokenEstimate(value: sum, isEstimated: true)
    }

    private static func isArabicScalar(_ v: UInt32) -> Bool {
        (0x0600...0x06FF).contains(v)
            || (0x0750...0x077F).contains(v)
            || (0x08A0...0x08FF).contains(v)
            || (0xFB50...0xFDFF).contains(v)
            || (0xFE70...0xFEFF).contains(v)
    }

    private static func isCJKScalar(_ v: UInt32) -> Bool {
        (0x4E00...0x9FFF).contains(v)
            || (0x3040...0x30FF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
    }

    private static func isCodeSymbolOrDigit(_ v: UInt32) -> Bool {
        (0x30...0x39).contains(v)
            || (0x21...0x2F).contains(v)
            || (0x3A...0x40).contains(v)
            || (0x5B...0x60).contains(v)
            || (0x7B...0x7E).contains(v)
    }
}
