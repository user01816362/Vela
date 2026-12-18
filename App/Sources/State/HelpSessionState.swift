import Foundation
import Observation
import VelaAssistant
import VelaCore

public struct HelpRenderedMessage: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let role: TranscriptRole
    public let rawMarkdown: String
    public let blocks: [MarkdownBlock]
    public let createdAt: Date
    public let isStreaming: Bool
    public let wasInterrupted: Bool

    public init(
        id: UUID,
        role: TranscriptRole,
        rawMarkdown: String,
        blocks: [MarkdownBlock],
        createdAt: Date,
        isStreaming: Bool = false,
        wasInterrupted: Bool = false
    ) {
        self.id = id
        self.role = role
        self.rawMarkdown = rawMarkdown
        self.blocks = blocks
        self.createdAt = createdAt
        self.isStreaming = isStreaming
        self.wasInterrupted = wasInterrupted
    }
}

/// Focused `@Observable` store for contextual offline-first help and optional chat (V17).
@MainActor
@Observable
public final class HelpSessionState {
    public var threadID: UUID = UUID()
    public var anchorAppID: UUID?
    public var anchorAppName: String?
    public var anchorJobID: UUID?
    public var isContextChipAttached: Bool = true
    public var deterministicAnswer: DeterministicHelpAnswer?
    public var currentContextFingerprint: String = ""
    public var isConversationExpanded: Bool = false
    public var messages: [HelpRenderedMessage] = []
    public var draftText: String = ""
    public var availableProviders: [AssistantProviderDescriptor] = [
        .offlineDeterministicPreset()
    ]
    public var selectedProviderID: String = "vela.offline.deterministic"
    public var selectedEffort: ReasoningEffortLevel = .auto
    public var streamState: StreamLifecycleState = .idle
    public var retainedContextSummary: RetainedContextSummary?
    public var pendingCloudPreview: RedactedOutgoingPreview?
    public var pendingQuestionForConsent: String?
    public var activeStreamTask: Task<Void, Never>?

    public var isAnswerOutdated: Bool {
        guard let answer = deterministicAnswer, !currentContextFingerprint.isEmpty else {
            return false
        }
        return answer.isOutdated(comparedTo: currentContextFingerprint)
    }

    public var selectedProvider: AssistantProviderDescriptor {
        availableProviders.first { $0.id == selectedProviderID } ?? .offlineDeterministicPreset()
    }

    public init() {}

    public func stopStreaming() {
        activeStreamTask?.cancel()
        activeStreamTask = nil
        if case .streaming(let requestID, let partial) = streamState {
            streamState = .cancelled(requestID: requestID, partialText: partial)
        }
    }

    public func startFreshThread() {
        stopStreaming()
        threadID = UUID()
        messages = []
        retainedContextSummary = nil
        pendingCloudPreview = nil
        pendingQuestionForConsent = nil
        streamState = .idle
    }
}
