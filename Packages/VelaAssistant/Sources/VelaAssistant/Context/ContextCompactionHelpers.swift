import Foundation

struct PreparedContextEntry: Sendable {
    let originalIndex: Int
    let fullMessage: OutgoingMessage
    let attachmentLiteMessage: OutgoingMessage
    let heavyAttachmentLabels: [String]
}

struct AtomicTurnGroup: Sendable {
    let originalStartIndex: Int
    let originalEndIndex: Int
    let entries: [PreparedContextEntry]
}

struct SerializedBudgetVerification: Sendable {
    let usage: ContextUsageBreakdown
    let serializedBytes: Int
    let fitsBudget: Bool
}

enum ContextCompactionHelpers: Sendable {
    static func removeStaleDiagnostics(from messages: [TranscriptMessage]) -> ([TranscriptMessage], Int) {
        var latestIndexByKey: [String: Int] = [:]
        for (idx, msg) in messages.enumerated() {
            if let key = msg.diagnosticKey, !key.isEmpty {
                latestIndexByKey[key] = idx
            }
        }
        var kept: [TranscriptMessage] = []
        var removed = 0
        for (idx, msg) in messages.enumerated() {
            if let key = msg.diagnosticKey, !key.isEmpty, latestIndexByKey[key] != idx {
                removed += 1
                continue
            }
            kept.append(msg)
        }
        return (kept, removed)
    }

    static func removeOrphanToolMessages(from messages: [TranscriptMessage]) -> [TranscriptMessage] {
        let callIDs = Set(messages.compactMap { $0.role == .toolCall ? $0.toolCallID : nil })
        let resultIDs = Set(messages.compactMap { $0.role == .toolResult ? $0.toolCallID : nil })
        let matchedIDs = callIDs.intersection(resultIDs)
        return messages.filter { msg in
            switch msg.role {
            case .toolCall, .toolResult:
                guard let id = msg.toolCallID else { return false }
                return matchedIDs.contains(id)
            case .user, .assistant, .systemNote:
                return true
            }
        }
    }

    static func prepareEntries(
        _ messages: [TranscriptMessage],
        maxInlineLogChars: Int,
        policy: RedactionPolicy,
        appliedRedactions: inout [RedactionCategory],
        substitutedLogRefs: inout [String]
    ) -> [PreparedContextEntry] {
        messages.enumerated().map { idx, msg in
            let contentText: String
            if msg.isOpaqueProviderItem {
                // Never edit an opaque provider item.
                contentText = msg.content
            } else {
                let outcome = RedactionGuard.redact(msg.content, policy: policy)
                mergeCategories(outcome.appliedCategories, into: &appliedRedactions)
                if outcome.redactedText.count > maxInlineLogChars && msg.role == .toolResult {
                    let refID = "log-ref-\(msg.id.uuidString.prefix(8))"
                    substitutedLogRefs.append(refID)
                    contentText = "[Substituted long log reference: \(refID) (\(outcome.redactedText.count) chars)]"
                } else {
                    contentText = outcome.redactedText
                }
            }

            var fullSummaries: [String] = []
            var fullAttachmentTokens = 0
            var liteSummaries: [String] = []
            var liteAttachmentTokens = 0
            var heavyLabels: [String] = []

            for attachment in msg.attachments {
                switch attachment {
                case .image(_, let label, let w, let h, let bytes):
                    let safeLabel = RedactionGuard.redactString(label, policy: policy)
                    fullSummaries.append("Image '\(safeLabel)' (\(w)x\(h), \(bytes) bytes)")
                    fullAttachmentTokens += TokenEstimator.estimateAttachment(attachment).value
                    heavyLabels.append(safeLabel)
                    liteSummaries.append("[Image omitted to fit context budget: \(safeLabel)]")
                    liteAttachmentTokens += 12
                case .logExcerpt(_, let refID, let lineCount, let logBody):
                    if logBody.count > maxInlineLogChars {
                        substitutedLogRefs.append(refID)
                        let refText = "[Log reference: \(refID) (\(lineCount) lines)]"
                        fullSummaries.append(refText)
                        fullAttachmentTokens += TokenEstimator.estimateText(refText).value
                        liteSummaries.append(refText)
                        liteAttachmentTokens += TokenEstimator.estimateText(refText).value
                    } else {
                        let red = RedactionGuard.redact(logBody, policy: policy)
                        mergeCategories(red.appliedCategories, into: &appliedRedactions)
                        fullSummaries.append(red.redactedText)
                        fullAttachmentTokens += TokenEstimator.estimateText(red.redactedText).value
                        liteSummaries.append("[Log reference: \(refID)]")
                        liteAttachmentTokens += 10
                    }
                case .fileMetadata(_, let label, let bytes):
                    let safeLabel = RedactionGuard.redactString(label, policy: policy)
                    let desc = "File '\(safeLabel)' (\(bytes) bytes)"
                    fullSummaries.append(desc)
                    fullAttachmentTokens += TokenEstimator.estimateAttachment(attachment).value
                    liteSummaries.append(desc)
                    liteAttachmentTokens += 10
                }
            }

            let textEstimate = TokenEstimator.estimateText(contentText)
            let fullMsg = OutgoingMessage(
                id: msg.id,
                role: msg.role,
                content: contentText,
                toolCallID: msg.toolCallID,
                toolName: msg.toolName,
                attachmentSummaries: fullSummaries,
                attachmentTokenEstimate: fullAttachmentTokens,
                isOpaqueProviderItem: msg.isOpaqueProviderItem,
                estimatedTokens: textEstimate
            )
            let liteMsg = OutgoingMessage(
                id: msg.id,
                role: msg.role,
                content: contentText,
                toolCallID: msg.toolCallID,
                toolName: msg.toolName,
                attachmentSummaries: liteSummaries,
                attachmentTokenEstimate: liteAttachmentTokens,
                isOpaqueProviderItem: msg.isOpaqueProviderItem,
                estimatedTokens: textEstimate
            )
            return PreparedContextEntry(
                originalIndex: idx,
                fullMessage: fullMsg,
                attachmentLiteMessage: liteMsg,
                heavyAttachmentLabels: heavyLabels
            )
        }
    }

    static func buildAtomicTurnGroups(from entries: [PreparedContextEntry]) -> [AtomicTurnGroup] {
        guard !entries.isEmpty else { return [] }
        var groups: [AtomicTurnGroup] = []
        var current: [PreparedContextEntry] = []
        var openCallIDs: Set<String> = []

        for entry in entries {
            let msg = entry.fullMessage
            let startsFreshTurn = msg.role == .user && !current.isEmpty && openCallIDs.isEmpty
            if startsFreshTurn {
                groups.append(AtomicTurnGroup(
                    originalStartIndex: current[0].originalIndex,
                    originalEndIndex: current[current.count - 1].originalIndex,
                    entries: current
                ))
                current = []
            }
            current.append(entry)
            if msg.role == .toolCall, let cid = msg.toolCallID {
                openCallIDs.insert(cid)
            } else if msg.role == .toolResult, let cid = msg.toolCallID {
                openCallIDs.remove(cid)
            }
        }
        if !current.isEmpty {
            groups.append(AtomicTurnGroup(
                originalStartIndex: current[0].originalIndex,
                originalEndIndex: current[current.count - 1].originalIndex,
                entries: current
            ))
        }
        return groups
    }

    static func verifySerializedRequest(
        systemText: String,
        toolSchemas: [String],
        handoffText: String?,
        messages: [OutgoingMessage],
        systemTokens: TokenEstimate,
        toolTokens: TokenEstimate,
        configuration: ContextBudgetConfiguration,
        hardInputLimit: Int?
    ) -> SerializedBudgetVerification {
        var serializedParts: [String] = [systemText]
        if let handoffText { serializedParts.append(handoffText) }
        serializedParts.append(contentsOf: toolSchemas)
        for msg in messages {
            serializedParts.append("\(msg.role.rawValue):\(msg.toolCallID ?? ""):\(msg.content)")
            serializedParts.append(contentsOf: msg.attachmentSummaries)
        }
        let serializedBytes = serializedParts.joined(separator: "\n").utf8.count
        let handoffTokens = handoffText.map { TokenEstimator.estimateText($0).value } ?? 0
        let historyTextTokens = handoffTokens + messages.reduce(0) { $0 + $1.estimatedTokens.value + 6 }
        let attachmentTokens = messages.reduce(0) { $0 + $1.attachmentTokenEstimate }

        let usage = ContextUsageBreakdown(
            systemTokens: systemTokens,
            toolSchemaTokens: toolTokens,
            historyTokens: TokenEstimate(value: historyTextTokens, isEstimated: true),
            attachmentTokens: TokenEstimate(value: attachmentTokens, isEstimated: true),
            expectedToolResultTokens: TokenEstimate(value: configuration.expectedToolResultTokens, isEstimated: true),
            outputAllowanceTokens: TokenEstimate(value: configuration.outputAllowanceTokens, isEstimated: true),
            reasoningAllowanceTokens: TokenEstimate(value: configuration.reasoningAllowanceTokens, isEstimated: true),
            reasoningCountedInOutputLimit: configuration.reasoningCountedInOutputLimit,
            contextWindowLimit: configuration.contextWindowTokens
        )

        let tokenOK = hardInputLimit.map { usage.activeInputTotal.value <= $0 } ?? true
        let bytesOK = configuration.maxSerializedBytes.map { serializedBytes <= $0 } ?? true
        return SerializedBudgetVerification(
            usage: usage,
            serializedBytes: serializedBytes,
            fitsBudget: tokenOK && bytesOK
        )
    }

    static func mergeCategories(_ incoming: [RedactionCategory], into target: inout [RedactionCategory]) {
        for category in incoming where !target.contains(category) {
            target.append(category)
        }
    }
}
