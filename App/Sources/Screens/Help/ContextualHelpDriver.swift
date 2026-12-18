import Foundation
import VelaAssistant
import VelaCore

/// Coordinates deterministic diagnosis refresh, redacted context budgeting, provider routing,
/// and incremental Markdown streaming for `ContextualHelpView`.
@MainActor
enum ContextualHelpDriver {
    static func refreshDeterministicGuidance(coordinator: VelaAppCoordinator) {
        let app = coordinator.help.isContextChipAttached
            ? coordinator.help.anchorAppID.flatMap { coordinator.library.record(id: $0) }
            : nil
        let job = coordinator.help.isContextChipAttached
            ? coordinator.help.anchorJobID.flatMap { coordinator.activity.job(id: $0) }
            : nil
        let input = HelpDiagnosticInput(
            app: app,
            job: job,
            readinessReport: nil,
            capacity: coordinator.activity.capacitySummary,
            activeAccountID: coordinator.store.activePurchasingAccountID,
            activeTeamID: coordinator.signingIdentities.first?.teamID,
            developerMode: .unknown,
            redactionPolicy: RedactionPolicy.fromApps(coordinator.library.records)
        )
        let answer = coordinator.diagnosticsEngine.diagnose(input)
        coordinator.help.deterministicAnswer = answer
        coordinator.help.currentContextFingerprint = answer.contextFingerprint
    }

    static func buildTranscriptSnapshot(coordinator: VelaAppCoordinator) -> ConversationTranscript {
        var transcript = ConversationTranscript(
            accountScopeID: coordinator.store.activePurchasingAccountID,
            title: coordinator.help.anchorAppName ?? "Vela Help"
        )
        for msg in coordinator.help.messages {
            let role: TranscriptRole = {
                switch msg.role {
                case .user: return .user
                default: return .assistant
                }
            }()
            transcript.append(
                TranscriptMessage(
                    id: msg.id,
                    branchID: transcript.activeBranchID,
                    role: role,
                    content: msg.rawMarkdown,
                    createdAt: msg.createdAt
                )
            )
        }
        return transcript
    }

    static func buildRedactedTranscriptExport(coordinator: VelaAppCoordinator) -> String {
        let policy = RedactionPolicy.fromApps(coordinator.library.records)
        return buildTranscriptSnapshot(coordinator: coordinator).exportRedactedMarkdown(policy: policy)
    }

    static func buildEvidenceJournal(coordinator: VelaAppCoordinator) -> TaskEvidenceJournal {
        var facts: [VerifiedFact] = []
        if let answer = coordinator.help.deterministicAnswer {
            for (index, bullet) in answer.evidenceBullets.enumerated() {
                facts.append(
                    VerifiedFact(
                        id: "evidence-\(index + 1)",
                        category: answer.category.rawValue,
                        statement: bullet,
                        evidenceSource: "DeterministicDiagnosticsEngine"
                    )
                )
            }
        }
        return TaskEvidenceJournal(
            currentGoal: coordinator.help.anchorAppName.map { "Diagnose \($0)" },
            verifiedFacts: facts
        )
    }

    static func sendFollowUp(
        coordinator: VelaAppCoordinator,
        locale: Locale,
        questionOverride: String? = nil,
        appendUserMessage: Bool = true,
        approvedConsent: CloudTransmissionConsent?,
        onProviderNotice: @escaping @MainActor (HelpBannerNotice?) -> Void
    ) {
        let sourceText = questionOverride ?? coordinator.help.draftText
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let policy = RedactionPolicy.fromApps(coordinator.library.records)
        if appendUserMessage {
            let userMessage = HelpRenderedMessage(
                id: UUID(),
                role: .user,
                rawMarkdown: trimmed,
                blocks: StreamingMarkdownEngine.parse(trimmed),
                createdAt: Date()
            )
            coordinator.help.messages.append(userMessage)
            coordinator.help.draftText = ""
        }
        onProviderNotice(nil)

        let outgoing = ContextBudgetManager().buildOutgoingContext(
            providerID: coordinator.help.selectedProviderID,
            systemInstructions: "Explain Vela signing, slot, refresh, and guest evidence concisely using verified facts only.",
            transcript: buildTranscriptSnapshot(coordinator: coordinator),
            journal: buildEvidenceJournal(coordinator: coordinator),
            configuration: ContextBudgetConfiguration(
                contextWindowTokens: coordinator.help.selectedProvider.contextWindowTokens
            ),
            redactionPolicy: policy
        )
        coordinator.help.retainedContextSummary = outgoing.retainedSummary

        coordinator.help.activeStreamTask?.cancel()
        coordinator.help.activeStreamTask = Task { @MainActor in
            let decision = await coordinator.providerRouter.prepareRoute(
                for: outgoing,
                providerID: coordinator.help.selectedProviderID,
                cloudConsent: approvedConsent,
                locale: locale
            )
            await handleRouteDecision(
                decision,
                coordinator: coordinator,
                question: trimmed,
                policy: policy,
                onProviderNotice: onProviderNotice
            )
        }
    }

    private static func handleRouteDecision(
        _ decision: ProviderRouteDecision,
        coordinator: VelaAppCoordinator,
        question: String,
        policy: RedactionPolicy,
        onProviderNotice: @escaping @MainActor (HelpBannerNotice?) -> Void
    ) async {
        switch decision {
        case .requiresCloudConsent(_, let preview):
            coordinator.help.pendingQuestionForConsent = question
            coordinator.help.pendingCloudPreview = preview
        case .offlineDeterministic(_, let notice):
            coordinator.help.pendingQuestionForConsent = nil
            onProviderNotice(notice.map(HelpBannerNotice.verbatim))
            emitDeterministicReply(coordinator: coordinator, question: question, policy: policy)
        case .readyLocalOnDevice:
            coordinator.help.pendingQuestionForConsent = nil
            await streamOnDeviceReply(coordinator: coordinator, question: question, policy: policy)
        case .readyOptInCloud(let provider, _, _, _):
            coordinator.help.pendingQuestionForConsent = nil
            onProviderNotice(
                .localized(
                    LocalizedStringResource(
                        "Cloud consent verified for \(provider.displayName). Using verified offline diagnostics until an external cloud adapter is configured.",
                        comment: "Notice shown when cloud consent succeeds without an external cloud transport configured."
                    )
                )
            )
            emitDeterministicReply(coordinator: coordinator, question: question, policy: policy)
        case .blocked(let reason, _, let nextStep):
            coordinator.help.pendingQuestionForConsent = nil
            onProviderNotice(.verbatim("\(reason) \(nextStep)"))
            emitDeterministicReply(coordinator: coordinator, question: question, policy: policy)
        }
    }

    private static func emitDeterministicReply(
        coordinator: VelaAppCoordinator,
        question: String,
        policy: RedactionPolicy
    ) {
        let app = coordinator.help.isContextChipAttached
            ? coordinator.help.anchorAppID.flatMap { coordinator.library.record(id: $0) }
            : nil
        let job = coordinator.help.isContextChipAttached
            ? coordinator.help.anchorJobID.flatMap { coordinator.activity.job(id: $0) }
            : nil
        let input = HelpDiagnosticInput(
            question: question,
            app: app,
            job: job,
            capacity: coordinator.activity.capacitySummary,
            activeAccountID: coordinator.store.activePurchasingAccountID,
            activeTeamID: coordinator.signingIdentities.first?.teamID,
            redactionPolicy: policy
        )
        let answer = coordinator.diagnosticsEngine.diagnose(input)
        var lines = ["### \(answer.headline)", "", answer.explanation]
        if !answer.evidenceBullets.isEmpty {
            lines.append("")
            lines.append("**Evidence**")
            for bullet in answer.evidenceBullets {
                lines.append("- \(bullet)")
            }
        }
        let markdown = lines.joined(separator: "\n")
        coordinator.help.messages.append(
            HelpRenderedMessage(
                id: UUID(),
                role: .assistant,
                rawMarkdown: markdown,
                blocks: StreamingMarkdownEngine.parse(markdown),
                createdAt: Date()
            )
        )
    }

    private static func streamOnDeviceReply(
        coordinator: VelaAppCoordinator,
        question: String,
        policy: RedactionPolicy
    ) async {
        let requestID = UUID()
        let messageID = UUID()
        var engine = StreamingMarkdownEngine()
        coordinator.help.streamState = .streaming(requestID: requestID, partialText: "")
        coordinator.help.messages.append(
            HelpRenderedMessage(
                id: messageID,
                role: .assistant,
                rawMarkdown: "",
                blocks: [],
                createdAt: Date(),
                isStreaming: true
            )
        )

        let runner = AppleOnDeviceSessionRunner()
        let safePrompt = RedactionGuard.redactString(question, policy: policy)
        do {
            for try await delta in runner.streamResponse(
                instructions: "Answer concisely about Vela app signing and status without inventing dates or executing actions.",
                prompt: safePrompt
            ) {
                if Task.isCancelled { break }
                engine.append(delta)
                updateStreamingMessage(coordinator: coordinator, id: messageID, engine: engine, isStreaming: true, interrupted: false)
                coordinator.help.streamState = .streaming(requestID: requestID, partialText: engine.rawSource)
            }
            engine.finish()
            let cancelled = Task.isCancelled
            updateStreamingMessage(coordinator: coordinator, id: messageID, engine: engine, isStreaming: false, interrupted: cancelled)
            coordinator.help.streamState = cancelled
                ? .cancelled(requestID: requestID, partialText: engine.rawSource)
                : .completed(requestID: requestID, finalText: engine.rawSource)
        } catch {
            engine.finish()
            updateStreamingMessage(coordinator: coordinator, id: messageID, engine: engine, isStreaming: false, interrupted: true)
            coordinator.help.streamState = .interrupted(
                requestID: requestID,
                partialText: engine.rawSource,
                canRetry: true,
                canContinue: false,
                reason: error.localizedDescription
            )
        }
    }

    private static func updateStreamingMessage(
        coordinator: VelaAppCoordinator,
        id: UUID,
        engine: StreamingMarkdownEngine,
        isStreaming: Bool,
        interrupted: Bool
    ) {
        guard let idx = coordinator.help.messages.firstIndex(where: { $0.id == id }) else { return }
        let existing = coordinator.help.messages[idx]
        coordinator.help.messages[idx] = HelpRenderedMessage(
            id: existing.id,
            role: existing.role,
            rawMarkdown: engine.rawSource,
            blocks: engine.blocks,
            createdAt: existing.createdAt,
            isStreaming: isStreaming,
            wasInterrupted: interrupted
        )
    }
}
