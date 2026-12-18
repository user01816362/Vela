import Foundation

public struct ContextBudgetConfiguration: Sendable, Codable, Hashable {
    public let contextWindowTokens: Int?
    public let targetFillRatio: Double
    public let outputAllowanceTokens: Int
    public let reasoningAllowanceTokens: Int
    public let reasoningCountedInOutputLimit: Bool
    public let expectedToolResultTokens: Int
    public let maxInlineLogCharacters: Int
    public let maxSerializedBytes: Int?
    public let maxOverflowRetries: Int

    public init(
        contextWindowTokens: Int? = nil,
        targetFillRatio: Double = 0.78,
        outputAllowanceTokens: Int = 1_024,
        reasoningAllowanceTokens: Int = 0,
        reasoningCountedInOutputLimit: Bool = false,
        expectedToolResultTokens: Int = 256,
        maxInlineLogCharacters: Int = 1_200,
        maxSerializedBytes: Int? = nil,
        maxOverflowRetries: Int = 1
    ) {
        self.contextWindowTokens = contextWindowTokens
        self.targetFillRatio = min(0.95, max(0.30, targetFillRatio))
        self.outputAllowanceTokens = max(0, outputAllowanceTokens)
        self.reasoningAllowanceTokens = max(0, reasoningAllowanceTokens)
        self.reasoningCountedInOutputLimit = reasoningCountedInOutputLimit
        self.expectedToolResultTokens = max(0, expectedToolResultTokens)
        self.maxInlineLogCharacters = max(128, maxInlineLogCharacters)
        self.maxSerializedBytes = maxSerializedBytes
        // Strictly capped at 1 overflow retry so compaction can never loop indefinitely.
        self.maxOverflowRetries = min(1, max(0, maxOverflowRetries))
    }
}

/// Builds the temporary redacted `OutgoingModelContext` from immutable `ConversationTranscript`
/// and `TaskEvidenceJournal`, enforcing atomic tool call/result pairing, stale diagnostic
/// deduplication, Arabic/attachment budgeting, post-compaction serialized verification, and max 1 retry.
public struct ContextBudgetManager: Sendable {
    public init() {}

    public func buildOutgoingContext(
        providerID: String,
        systemInstructions: String,
        transcript: ConversationTranscript,
        journal: TaskEvidenceJournal,
        toolSchemas: [String] = [],
        configuration: ContextBudgetConfiguration = ContextBudgetConfiguration(),
        redactionPolicy: RedactionPolicy = RedactionPolicy()
    ) -> OutgoingModelContext {
        var appliedRedactions: [RedactionCategory] = []
        let sysRedaction = RedactionGuard.redact(systemInstructions, policy: redactionPolicy)
        ContextCompactionHelpers.mergeCategories(sysRedaction.appliedCategories, into: &appliedRedactions)

        let activeMessages = transcript.activeMessages()
        let (dedupedMessages, removedStaleCount) = ContextCompactionHelpers.removeStaleDiagnostics(from: activeMessages)
        let pairedMessages = ContextCompactionHelpers.removeOrphanToolMessages(from: dedupedMessages)

        var substitutedLogRefs: [String] = []
        let preparedEntries = ContextCompactionHelpers.prepareEntries(
            pairedMessages,
            maxInlineLogChars: configuration.maxInlineLogCharacters,
            policy: redactionPolicy,
            appliedRedactions: &appliedRedactions,
            substitutedLogRefs: &substitutedLogRefs
        )

        let atomicGroups = ContextCompactionHelpers.buildAtomicTurnGroups(from: preparedEntries)
        let systemEstimate = TokenEstimator.estimateText(sysRedaction.redactedText)
        let toolEstimate = TokenEstimator.estimateToolSchemas(toolSchemas)
        let hardInputLimit = computeHardInputLimit(configuration: configuration)
        let targetInputLimit = hardInputLimit.map { max(128, Int(Double($0) * configuration.targetFillRatio)) }

        var selectedGroupStart = 0
        var omittedRanges: [OmittedMessageRange] = []
        var droppedAttachments: [String] = []

        if let targetLimit = targetInputLimit {
            while selectedGroupStart + 1 < atomicGroups.count {
                let candidateMsgs = flattenGroups(atomicGroups[selectedGroupStart...], dropHeavyAttachments: false)
                let handoff = buildHandoffText(
                    journal: journal,
                    omittedRanges: omittedRanges,
                    policy: redactionPolicy,
                    appliedRedactions: &appliedRedactions
                )
                let totalTokens = measureInputTokens(
                    systemTokens: systemEstimate.value,
                    toolTokens: toolEstimate.value,
                    handoffText: handoff,
                    messages: candidateMsgs
                )
                if totalTokens <= targetLimit {
                    break
                }
                let omitted = atomicGroups[selectedGroupStart]
                omittedRanges.append(OmittedMessageRange(
                    startIndex: omitted.originalStartIndex,
                    endIndex: omitted.originalEndIndex,
                    messageCount: omitted.entries.count,
                    reason: "Compacted older complete turn to fit context budget.",
                    retrievalLinkID: "transcript:\(transcript.threadID.uuidString):\(omitted.originalStartIndex)-\(omitted.originalEndIndex)"
                ))
                selectedGroupStart += 1
            }
        }

        // Post-compaction serialized-request verification (catches oversized 1–2 turn conversations!).
        var overflowRetryCount = 0
        var currentMessages = flattenGroups(atomicGroups[selectedGroupStart...], dropHeavyAttachments: false)
        var handoffText = buildHandoffText(
            journal: journal,
            omittedRanges: omittedRanges,
            policy: redactionPolicy,
            appliedRedactions: &appliedRedactions
        )
        var verification = ContextCompactionHelpers.verifySerializedRequest(
            systemText: sysRedaction.redactedText,
            toolSchemas: toolSchemas,
            handoffText: handoffText,
            messages: currentMessages,
            systemTokens: systemEstimate,
            toolTokens: toolEstimate,
            configuration: configuration,
            hardInputLimit: hardInputLimit
        )

        // At most ONE overflow compaction retry before offering a smaller selection or new branch.
        if !verification.fitsBudget && configuration.maxOverflowRetries >= 1 {
            overflowRetryCount = 1
            for group in atomicGroups[selectedGroupStart...] {
                for entry in group.entries {
                    droppedAttachments.append(contentsOf: entry.heavyAttachmentLabels)
                }
            }
            while selectedGroupStart + 1 < atomicGroups.count {
                let omitted = atomicGroups[selectedGroupStart]
                omittedRanges.append(OmittedMessageRange(
                    startIndex: omitted.originalStartIndex,
                    endIndex: omitted.originalEndIndex,
                    messageCount: omitted.entries.count,
                    reason: "Overflow retry compacted older turn to protect budget.",
                    retrievalLinkID: "transcript:\(transcript.threadID.uuidString):\(omitted.originalStartIndex)-\(omitted.originalEndIndex)"
                ))
                selectedGroupStart += 1
            }
            currentMessages = flattenGroups(atomicGroups[selectedGroupStart...], dropHeavyAttachments: true)
            handoffText = buildHandoffText(
                journal: journal,
                omittedRanges: omittedRanges,
                policy: redactionPolicy,
                appliedRedactions: &appliedRedactions
            )
            verification = ContextCompactionHelpers.verifySerializedRequest(
                systemText: sysRedaction.redactedText,
                toolSchemas: toolSchemas,
                handoffText: handoffText,
                messages: currentMessages,
                systemTokens: systemEstimate,
                toolTokens: toolEstimate,
                configuration: configuration,
                hardInputLimit: hardInputLimit
            )
        }

        let summary = buildRetainedSummary(
            journal: journal,
            omittedRanges: omittedRanges,
            substitutedLogRefs: substitutedLogRefs,
            removedStaleCount: removedStaleCount,
            droppedAttachments: droppedAttachments,
            policy: redactionPolicy
        )

        return OutgoingModelContext(
            providerID: providerID,
            accountScopeID: transcript.accountScopeID,
            systemInstructions: sysRedaction.redactedText,
            handoffSummary: handoffText,
            messages: currentMessages,
            toolSchemaCount: toolSchemas.count,
            retainedSummary: summary,
            usageBreakdown: verification.usage,
            serializedByteCount: verification.serializedBytes,
            fitsBudget: verification.fitsBudget,
            overflowRetryCount: overflowRetryCount,
            requiresUserSelectionOrNewBranch: !verification.fitsBudget,
            redactionCategories: appliedRedactions
        )
    }

    private func flattenGroups(
        _ groups: ArraySlice<AtomicTurnGroup>,
        dropHeavyAttachments: Bool
    ) -> [OutgoingMessage] {
        groups.flatMap { group in
            group.entries.map { dropHeavyAttachments ? $0.attachmentLiteMessage : $0.fullMessage }
        }
    }

    private func computeHardInputLimit(configuration: ContextBudgetConfiguration) -> Int? {
        guard let window = configuration.contextWindowTokens else { return nil }
        let incrementalReasoning = configuration.reasoningCountedInOutputLimit ? 0 : configuration.reasoningAllowanceTokens
        let overhead = configuration.outputAllowanceTokens + configuration.expectedToolResultTokens + incrementalReasoning
        return max(128, window - overhead)
    }

    private func measureInputTokens(
        systemTokens: Int,
        toolTokens: Int,
        handoffText: String?,
        messages: [OutgoingMessage]
    ) -> Int {
        let handoffTokens = handoffText.map { TokenEstimator.estimateText($0).value } ?? 0
        let msgTokens = messages.reduce(0) { acc, m in
            acc + m.estimatedTokens.value + m.attachmentTokenEstimate + 6
        }
        return systemTokens + toolTokens + handoffTokens + msgTokens
    }

    private func buildHandoffText(
        journal: TaskEvidenceJournal,
        omittedRanges: [OmittedMessageRange],
        policy: RedactionPolicy,
        appliedRedactions: inout [RedactionCategory]
    ) -> String? {
        var lines: [String] = []
        if let goal = journal.currentGoal, !goal.isEmpty {
            let red = RedactionGuard.redact(goal, policy: policy)
            ContextCompactionHelpers.mergeCategories(red.appliedCategories, into: &appliedRedactions)
            lines.append("Goal: \(red.redactedText)")
        }
        for constraint in journal.explicitConstraints {
            let red = RedactionGuard.redact(constraint, policy: policy)
            ContextCompactionHelpers.mergeCategories(red.appliedCategories, into: &appliedRedactions)
            lines.append("Constraint: \(red.redactedText)")
        }
        for correction in journal.userCorrections {
            let red = RedactionGuard.redact(correction, policy: policy)
            ContextCompactionHelpers.mergeCategories(red.appliedCategories, into: &appliedRedactions)
            lines.append("Correction: \(red.redactedText)")
        }
        for question in journal.unresolvedQuestions {
            let red = RedactionGuard.redact(question, policy: policy)
            ContextCompactionHelpers.mergeCategories(red.appliedCategories, into: &appliedRedactions)
            lines.append("Open question: \(red.redactedText)")
        }
        for fact in journal.verifiedFacts {
            let red = RedactionGuard.redact(fact.statement, policy: policy)
            ContextCompactionHelpers.mergeCategories(red.appliedCategories, into: &appliedRedactions)
            lines.append("Verified fact [\(fact.id)]: \(red.redactedText)")
        }
        if !omittedRanges.isEmpty {
            lines.append("Omitted earlier turns: \(omittedRanges.count) range(s) retained in local transcript.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private func buildRetainedSummary(
        journal: TaskEvidenceJournal,
        omittedRanges: [OmittedMessageRange],
        substitutedLogRefs: [String],
        removedStaleCount: Int,
        droppedAttachments: [String],
        policy: RedactionPolicy
    ) -> RetainedContextSummary {
        let goal = journal.currentGoal.map { RedactionGuard.redactString($0, policy: policy) }
        let facts = journal.verifiedFacts.map { RedactionGuard.redactString($0.statement, policy: policy) }
        let constraints = RedactionGuard.redactLines(journal.explicitConstraints, policy: policy)
        let corrections = RedactionGuard.redactLines(journal.userCorrections, policy: policy)
        let questions = RedactionGuard.redactLines(journal.unresolvedQuestions, policy: policy)

        var overview: [String] = []
        if let goal { overview.append("Goal: \(goal)") }
        if !constraints.isEmpty { overview.append("Constraints: \(constraints.joined(separator: "; "))") }
        if !facts.isEmpty { overview.append("Verified facts: \(facts.count) retained") }
        if !omittedRanges.isEmpty {
            let totalOmitted = omittedRanges.reduce(0) { $0 + $1.messageCount }
            overview.append("Omitted turns: \(totalOmitted) older message(s) kept in full local transcript")
        }
        if !substitutedLogRefs.isEmpty {
            overview.append("Substituted log references: \(substitutedLogRefs.joined(separator: ", "))")
        }
        if removedStaleCount > 0 {
            overview.append("Removed stale duplicate diagnostics: \(removedStaleCount)")
        }
        if !droppedAttachments.isEmpty {
            overview.append("Attachments omitted for budget: \(droppedAttachments.joined(separator: ", "))")
        }

        return RetainedContextSummary(
            currentGoal: goal,
            retainedFacts: facts,
            retainedConstraints: constraints,
            retainedCorrections: corrections,
            unresolvedQuestions: questions,
            omittedMessageRanges: omittedRanges,
            substitutedLogReferences: substitutedLogRefs,
            removedStaleDiagnosticCount: removedStaleCount,
            droppedAttachmentLabels: droppedAttachments,
            readableOverview: overview.isEmpty ? "Full active conversation retained." : overview.joined(separator: "\n")
        )
    }
}
