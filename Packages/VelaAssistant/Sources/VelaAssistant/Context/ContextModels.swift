import Foundation

public struct TokenEstimate: Sendable, Codable, Hashable {
    public let value: Int
    public let isEstimated: Bool

    public init(value: Int, isEstimated: Bool = true) {
        self.value = max(0, value)
        self.isEstimated = isEstimated
    }

    public var displayLabel: String {
        isEstimated ? "Estimated \(value) tokens" : "\(value) tokens"
    }
}

public enum ContextAttachment: Sendable, Codable, Hashable {
    case image(id: String, label: String, pixelWidth: Int, pixelHeight: Int, byteCount: Int)
    case logExcerpt(id: String, referenceID: String, lineCount: Int, content: String)
    case fileMetadata(id: String, label: String, byteCount: Int)

    public var id: String {
        switch self {
        case .image(let id, _, _, _, _),
             .logExcerpt(let id, _, _, _),
             .fileMetadata(let id, _, _):
            return id
        }
    }
}

public enum TranscriptRole: String, Sendable, Codable, Hashable, CaseIterable {
    case user
    case assistant
    case toolCall
    case toolResult
    case systemNote
}

public struct TranscriptMessage: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public let branchID: UUID
    public let parentMessageID: UUID?
    public let role: TranscriptRole
    public let content: String
    public let attachments: [ContextAttachment]
    public let toolCallID: String?
    public let toolName: String?
    public let isOpaqueProviderItem: Bool
    public let diagnosticKey: String?
    public let isApprovedOperationReceipt: Bool
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        branchID: UUID,
        parentMessageID: UUID? = nil,
        role: TranscriptRole,
        content: String,
        attachments: [ContextAttachment] = [],
        toolCallID: String? = nil,
        toolName: String? = nil,
        isOpaqueProviderItem: Bool = false,
        diagnosticKey: String? = nil,
        isApprovedOperationReceipt: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.branchID = branchID
        self.parentMessageID = parentMessageID
        self.role = role
        self.content = content
        self.attachments = attachments
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.isOpaqueProviderItem = isOpaqueProviderItem
        self.diagnosticKey = diagnosticKey
        self.isApprovedOperationReceipt = isApprovedOperationReceipt
        self.createdAt = createdAt
    }
}

public struct ConversationBranch: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public let parentBranchID: UUID?
    public let forkedFromMessageID: UUID?
    public var messageIDs: [UUID]
    public let createdAt: Date
    public let didSuppressApprovedOperationReplay: Bool

    public init(
        id: UUID = UUID(),
        parentBranchID: UUID? = nil,
        forkedFromMessageID: UUID? = nil,
        messageIDs: [UUID] = [],
        createdAt: Date = Date(),
        didSuppressApprovedOperationReplay: Bool = false
    ) {
        self.id = id
        self.parentBranchID = parentBranchID
        self.forkedFromMessageID = forkedFromMessageID
        self.messageIDs = messageIDs
        self.createdAt = createdAt
        self.didSuppressApprovedOperationReplay = didSuppressApprovedOperationReplay
    }
}

/// Store 1: Immutable user-visible conversation transcript.
/// Editing an earlier message creates a new branch and NEVER mutates prior history
/// or automatically replays approved operations.
public struct ConversationTranscript: Sendable, Codable, Hashable {
    public let threadID: UUID
    public let accountScopeID: String?
    public var title: String
    public private(set) var activeBranchID: UUID
    public private(set) var branches: [UUID: ConversationBranch]
    public private(set) var messagesByID: [UUID: TranscriptMessage]

    public init(
        threadID: UUID = UUID(),
        accountScopeID: String? = nil,
        title: String = "Help",
        initialBranchID: UUID = UUID(),
        createdAt: Date = Date()
    ) {
        self.threadID = threadID
        self.accountScopeID = accountScopeID
        self.title = title
        self.activeBranchID = initialBranchID
        self.branches = [
            initialBranchID: ConversationBranch(id: initialBranchID, createdAt: createdAt),
        ]
        self.messagesByID = [:]
    }

    public mutating func append(_ message: TranscriptMessage) {
        messagesByID[message.id] = message
        if var branch = branches[message.branchID] {
            branch.messageIDs.append(message.id)
            branches[message.branchID] = branch
        } else {
            branches[message.branchID] = ConversationBranch(
                id: message.branchID,
                messageIDs: [message.id],
                createdAt: message.createdAt
            )
        }
    }

    public mutating func switchBranch(to branchID: UUID) -> Bool {
        guard branches[branchID] != nil else { return false }
        activeBranchID = branchID
        return true
    }

    /// Forks a new branch from before `messageID` with the edited content.
    /// Original branch stays immutable and approved operations after the edit point are never replayed.
    @discardableResult
    public mutating func editMessage(
        id messageID: UUID,
        newContent: String,
        newBranchID: UUID = UUID(),
        editedMessageID: UUID = UUID(),
        at timestamp: Date = Date()
    ) -> ConversationBranch? {
        guard let currentBranch = branches[activeBranchID],
              let targetIndex = currentBranch.messageIDs.firstIndex(of: messageID),
              let original = messagesByID[messageID] else {
            return nil
        }

        let prefixIDs = Array(currentBranch.messageIDs[..<targetIndex])
        let abandonedSuffixIDs = currentBranch.messageIDs[(targetIndex + 1)...]
        let hadApprovedOperations = abandonedSuffixIDs.contains { id in
            messagesByID[id]?.isApprovedOperationReceipt == true
        }

        let editedMessage = TranscriptMessage(
            id: editedMessageID,
            branchID: newBranchID,
            parentMessageID: prefixIDs.last,
            role: original.role,
            content: newContent,
            attachments: original.attachments,
            toolCallID: nil,
            toolName: nil,
            isOpaqueProviderItem: false,
            diagnosticKey: original.diagnosticKey,
            isApprovedOperationReceipt: false,
            createdAt: timestamp
        )
        messagesByID[editedMessage.id] = editedMessage

        let newBranch = ConversationBranch(
            id: newBranchID,
            parentBranchID: activeBranchID,
            forkedFromMessageID: messageID,
            messageIDs: prefixIDs + [editedMessage.id],
            createdAt: timestamp,
            didSuppressApprovedOperationReplay: hadApprovedOperations
        )
        branches[newBranchID] = newBranch
        activeBranchID = newBranchID
        return newBranch
    }

    public func activeMessages() -> [TranscriptMessage] {
        messages(in: activeBranchID)
    }

    public func messages(in branchID: UUID) -> [TranscriptMessage] {
        guard let branch = branches[branchID] else { return [] }
        return branch.messageIDs.compactMap { messagesByID[$0] }
    }

    public func exportRedactedMarkdown(policy: RedactionPolicy = RedactionPolicy()) -> String {
        var lines: [String] = ["# \(RedactionGuard.redactString(title, policy: policy))"]
        for message in activeMessages() {
            let roleHeading = message.role.rawValue.uppercased()
            let scrubbed = RedactionGuard.redactString(message.content, policy: policy)
            lines.append("\n## \(roleHeading)\n\(scrubbed)")
        }
        return lines.joined(separator: "\n")
    }
}

public struct VerifiedFact: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let category: String
    public let statement: String
    public let evidenceSource: String
    public let isPortableAcrossProviders: Bool
    public let recordedAt: Date

    public init(
        id: String,
        category: String,
        statement: String,
        evidenceSource: String,
        isPortableAcrossProviders: Bool = true,
        recordedAt: Date = Date()
    ) {
        self.id = id
        self.category = category
        self.statement = statement
        self.evidenceSource = evidenceSource
        self.isPortableAcrossProviders = isPortableAcrossProviders
        self.recordedAt = recordedAt
    }
}

public struct OperationReceipt: Identifiable, Sendable, Codable, Hashable {
    public var id: String { callID }
    public let receiptID: String
    public let callID: String
    public let operationName: String
    public let outcomeSummary: String
    public let succeeded: Bool
    public let recordedAt: Date

    public init(
        receiptID: String = UUID().uuidString,
        callID: String,
        operationName: String,
        outcomeSummary: String,
        succeeded: Bool,
        recordedAt: Date = Date()
    ) {
        self.receiptID = receiptID
        self.callID = callID
        self.operationName = operationName
        self.outcomeSummary = outcomeSummary
        self.succeeded = succeeded
        self.recordedAt = recordedAt
    }
}

/// Store 2: Verified facts, constraints, corrections, and deduplicated durable operation receipts.
/// Summaries are NEVER authority for privileged actions.
public struct TaskEvidenceJournal: Sendable, Codable, Hashable {
    public var currentGoal: String?
    public var explicitConstraints: [String]
    public var userCorrections: [String]
    public var unresolvedQuestions: [String]
    public var verifiedFacts: [VerifiedFact]
    public private(set) var receiptsByCallID: [String: OperationReceipt]

    public init(
        currentGoal: String? = nil,
        explicitConstraints: [String] = [],
        userCorrections: [String] = [],
        unresolvedQuestions: [String] = [],
        verifiedFacts: [VerifiedFact] = [],
        receiptsByCallID: [String: OperationReceipt] = [:]
    ) {
        self.currentGoal = currentGoal
        self.explicitConstraints = explicitConstraints
        self.userCorrections = userCorrections
        self.unresolvedQuestions = unresolvedQuestions
        self.verifiedFacts = verifiedFacts
        self.receiptsByCallID = receiptsByCallID
    }

    /// Records an operation receipt keyed by `callID`.
    /// Duplicate tool events return `false` so repeated events produce a single durable receipt.
    @discardableResult
    public mutating func recordReceipt(_ receipt: OperationReceipt) -> Bool {
        guard receiptsByCallID[receipt.callID] == nil else {
            return false
        }
        receiptsByCallID[receipt.callID] = receipt
        return true
    }

    public func portableRedactedFacts(policy: RedactionPolicy = RedactionPolicy()) -> [VerifiedFact] {
        verifiedFacts
            .filter(\.isPortableAcrossProviders)
            .map { fact in
                VerifiedFact(
                    id: fact.id,
                    category: fact.category,
                    statement: RedactionGuard.redactString(fact.statement, policy: policy),
                    evidenceSource: RedactionGuard.redactString(fact.evidenceSource, policy: policy),
                    isPortableAcrossProviders: true,
                    recordedAt: fact.recordedAt
                )
            }
    }
}
