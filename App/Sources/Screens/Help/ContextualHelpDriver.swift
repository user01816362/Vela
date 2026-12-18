import Foundation
import Observation
import VelaAssistant
import VelaCore

/// Token count snapshot emitted at the end of a cloud streaming turn.
public struct CloudTokenUsage: Equatable, Sendable {
    public let inputTokens: Int?
    public let outputTokens: Int?
}

/// Coordinates live deterministic diagnostics, thread & draft persistence, redacted context
/// budgeting, host-only cloud API key resolution, and real SSE / on-device Markdown streaming.
@MainActor
@Observable
final class ContextualHelpDriver {
    private(set) var cloudAPIKeyStore: CloudAPIKeyStore
    let cloudStreamingClient: CloudSSEStreamingClient

    private(set) var configuredCloudProviderIDs: Set<String> = []
    private(set) var activeStatusNote: String? = nil
    private(set) var lastTokenUsage: CloudTokenUsage? = nil
    private(set) var lastSubmittedQuestion: String? = nil

    private let hasInjectedKeyStore: Bool
    private var didBindCoordinatorKeyStore: Bool = false
    private var cachedSecretTokens: [String] = []

    init(
        cloudAPIKeyStore: CloudAPIKeyStore? = nil,
        cloudStreamingClient: CloudSSEStreamingClient = CloudSSEStreamingClient()
    ) {
        if let cloudAPIKeyStore {
            self.cloudAPIKeyStore = cloudAPIKeyStore
            self.hasInjectedKeyStore = true
        } else {
            self.cloudAPIKeyStore = CloudAPIKeyStore()
            self.hasInjectedKeyStore = false
        }
        self.cloudStreamingClient = cloudStreamingClient
    }

    func syncProviders(coordinator: VelaAppCoordinator) async {
        if !hasInjectedKeyStore && !didBindCoordinatorKeyStore {
            cloudAPIKeyStore = coordinator.makeCloudAPIKeyStore()
            didBindCoordinatorKeyStore = true
        }
        configuredCloudProviderIDs = await coordinator.syncAssistantProviders(using: cloudAPIKeyStore)
        cachedSecretTokens = await cloudAPIKeyStore.allSecretsForRedaction()
    }

    func refreshDeterministicGuidance(coordinator: VelaAppCoordinator) async {
        let context = currentHelpContext(coordinator: coordinator, question: nil)
        let policy = await coordinator.redactionPolicy(using: cloudAPIKeyStore)
        cachedSecretTokens = policy.customSecretTokens
        let input = await coordinator.makeLiveHelpDiagnosticInput(for: context, redactionPolicy: policy)
        let answer = coordinator.diagnosticsEngine.diagnose(input)
        coordinator.help.deterministicAnswer = answer
        coordinator.help.currentContextFingerprint = answer.contextFingerprint
    }

    func restoreThreadAndDraft(coordinator: VelaAppCoordinator) async {
        let threadID = coordinator.help.threadID
        if coordinator.help.messages.isEmpty,
           let saved = try? await coordinator.providerRouter.thread(id: threadID) {
            let restored = saved.activeMessages().map { msg in
                HelpRenderedMessage(
                    id: msg.id,
                    role: msg.role,
                    rawMarkdown: msg.content,
                    blocks: StreamingMarkdownEngine.parse(msg.content),
                    createdAt: msg.createdAt
                )
            }
            if !restored.isEmpty {
                coordinator.help.messages = restored
            }
        }
        if coordinator.help.draftText.isEmpty {
            let savedDraft = await coordinator.providerRouter.draft(forThread: threadID)
            if !savedDraft.isEmpty {
                coordinator.help.draftText = savedDraft
            }
        }
    }

    func persistDraft(_ draft: String, coordinator: VelaAppCoordinator) {
        let threadID = coordinator.help.threadID
        Task {
            await coordinator.providerRouter.saveDraft(draft, forThread: threadID)
        }
    }

    func buildTranscriptSnapshot(coordinator: VelaAppCoordinator) -> ConversationTranscript {
        var transcript = ConversationTranscript(
            threadID: coordinator.help.threadID,
            accountScopeID: coordinator.store.activePurchasingAccountID,
            title: coordinator.help.anchorAppName ?? "Vela Help"
        )
        for msg in coordinator.help.messages {
            let role: TranscriptRole = (msg.role == .user) ? .user : .assistant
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

    func buildRedactedTranscriptExport(coordinator: VelaAppCoordinator) -> String {
        let policy = RedactionPolicy.fromApps(
            coordinator.library.records,
            customSecretTokens: cachedSecretTokens
        )
        return buildTranscriptSnapshot(coordinator: coordinator).exportRedactedMarkdown(policy: policy)
    }

    func buildEvidenceJournal(coordinator: VelaAppCoordinator) -> TaskEvidenceJournal {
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
        let context = currentHelpContext(coordinator: coordinator, question: nil)
        facts.append(contentsOf: coordinator.liveDiagnosticContextFacts(for: context))
        return TaskEvidenceJournal(
            currentGoal: coordinator.help.anchorAppName.map { "Diagnose \($0)" },
            verifiedFacts: facts
        )
    }

    func stopStreaming(coordinator: VelaAppCoordinator) {
        let threadID = coordinator.help.threadID
        coordinator.help.stopStreaming()
        activeStatusNote = nil
        Task {
            await coordinator.providerRouter.stopGeneration(threadID: threadID)
        }
    }

    func startFreshThread(coordinator: VelaAppCoordinator) {
        let previousThreadID = coordinator.help.threadID
        stopStreaming(coordinator: coordinator)
        coordinator.help.startFreshThread()
        activeStatusNote = nil
        lastTokenUsage = nil
        lastSubmittedQuestion = nil
        Task {
            await coordinator.providerRouter.saveDraft("", forThread: previousThreadID)
        }
    }

    func sendFollowUp(
        coordinator: VelaAppCoordinator,
        locale: Locale,
        questionOverride: String? = nil,
        appendUserMessage: Bool = true,
        approvedConsent: CloudTransmissionConsent?,
        onProviderNotice: @escaping @MainActor (HelpBannerNotice?) -> Void,
        onMissingAPIKey: @escaping @MainActor (AssistantProviderDescriptor) -> Void
    ) {
        let sourceText = questionOverride ?? coordinator.help.draftText
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        lastSubmittedQuestion = trimmed
        activeStatusNote = nil
        lastTokenUsage = nil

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
        } else if let last = coordinator.help.messages.last,
                  last.role == .assistant,
                  last.wasInterrupted,
                  last.rawMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            coordinator.help.messages.removeLast()
        }
        onProviderNotice(nil)

        coordinator.help.activeStreamTask?.cancel()
        coordinator.help.activeStreamTask = Task { @MainActor in
            let threadID = coordinator.help.threadID
            let policy = await coordinator.redactionPolicy(using: cloudAPIKeyStore)
            cachedSecretTokens = policy.customSecretTokens
            await coordinator.providerRouter.saveDraft("", forThread: threadID)
            try? await coordinator.providerRouter.storeThread(buildTranscriptSnapshot(coordinator: coordinator))

            let outgoing = ContextBudgetManager().buildOutgoingContext(
                providerID: coordinator.help.selectedProviderID,
                systemInstructions: "Explain Vela signing, slot, refresh, store, and guest evidence concisely using verified facts only.",
                transcript: buildTranscriptSnapshot(coordinator: coordinator),
                journal: buildEvidenceJournal(coordinator: coordinator),
                configuration: ContextBudgetConfiguration(
                    contextWindowTokens: coordinator.help.selectedProvider.contextWindowTokens
                ),
                redactionPolicy: policy
            )
            coordinator.help.retainedContextSummary = outgoing.retainedSummary

            let decision = await coordinator.providerRouter.prepareRoute(
                for: outgoing,
                providerID: coordinator.help.selectedProviderID,
                cloudConsent: approvedConsent,
                locale: locale
            )
            await handleRouteDecision(
                decision,
                outgoing: outgoing,
                coordinator: coordinator,
                question: trimmed,
                policy: policy,
                onProviderNotice: onProviderNotice,
                onMissingAPIKey: onMissingAPIKey
            )
        }
    }

    func emitOfflineFallbackReply(coordinator: VelaAppCoordinator, question: String?) async {
        let offline = AssistantProviderDescriptor.offlineDeterministicPreset()
        coordinator.help.selectedProviderID = offline.id
        coordinator.help.pendingCloudPreview = nil
        coordinator.help.pendingQuestionForConsent = nil
        coordinator.help.streamState = .idle
        activeStatusNote = nil

        let policy = await coordinator.redactionPolicy(using: cloudAPIKeyStore)
        cachedSecretTokens = policy.customSecretTokens
        _ = try? await coordinator.providerRouter.switchProvider(
            to: offline.id,
            threadID: coordinator.help.threadID,
            journal: buildEvidenceJournal(coordinator: coordinator),
            explicitApprovalAfterPartialOutput: true,
            policy: policy
        )
        await emitDeterministicReply(
            coordinator: coordinator,
            question: question ?? lastSubmittedQuestion ?? "",
            policy: policy
        )
    }

    func setActiveStatusNote(_ note: String?) {
        activeStatusNote = note
    }

    func setLastTokenUsage(_ usage: CloudTokenUsage?) {
        lastTokenUsage = usage
    }

    func currentHelpContext(coordinator: VelaAppCoordinator, question: String?) -> HelpContext {
        guard coordinator.help.isContextChipAttached else {
            return HelpContext(appID: nil, jobID: nil, question: question)
        }
        return HelpContext(
            appID: coordinator.help.anchorAppID,
            jobID: coordinator.help.anchorJobID,
            question: question
        )
    }

    private func handleRouteDecision(
        _ decision: ProviderRouteDecision,
        outgoing: OutgoingModelContext,
        coordinator: VelaAppCoordinator,
        question: String,
        policy: RedactionPolicy,
        onProviderNotice: @escaping @MainActor (HelpBannerNotice?) -> Void,
        onMissingAPIKey: @escaping @MainActor (AssistantProviderDescriptor) -> Void
    ) async {
        switch decision {
        case .requiresCloudConsent(let provider, let preview):
            let savedKey = try? await cloudAPIKeyStore.loadAPIKey(forProviderID: provider.id)
            guard let savedKey, !savedKey.isEmpty else {
                coordinator.help.pendingQuestionForConsent = question
                coordinator.help.pendingCloudPreview = nil
                onMissingAPIKey(provider)
                return
            }
            coordinator.help.pendingQuestionForConsent = question
            coordinator.help.pendingCloudPreview = preview

        case .offlineDeterministic(_, let notice):
            coordinator.help.pendingQuestionForConsent = nil
            onProviderNotice(notice.map(HelpBannerNotice.verbatim))
            await emitDeterministicReply(coordinator: coordinator, question: question, policy: policy)

        case .readyLocalOnDevice:
            coordinator.help.pendingQuestionForConsent = nil
            await streamOnDeviceReply(coordinator: coordinator, question: question, policy: policy)

        case .readyOptInCloud(let provider, let validatedEndpoint, let effortResolution, let consent):
            coordinator.help.pendingQuestionForConsent = nil
            let preview = RedactedOutgoingPreview.build(
                from: outgoing,
                provider: provider,
                destinationHost: validatedEndpoint.host
            )
            guard consent.satisfies(preview) else {
                coordinator.help.pendingQuestionForConsent = question
                coordinator.help.pendingCloudPreview = preview
                return
            }
            guard let apiKey = try? await cloudAPIKeyStore.loadAPIKey(forProviderID: provider.id),
                  !apiKey.isEmpty else {
                coordinator.help.pendingQuestionForConsent = question
                onMissingAPIKey(provider)
                return
            }
            await streamCloudReply(
                provider: provider,
                preview: preview,
                consent: consent,
                outgoing: outgoing,
                effort: effortResolution.effective,
                apiKey: apiKey,
                policy: policy,
                coordinator: coordinator
            )

        case .blocked(let reason, _, let nextStep):
            coordinator.help.pendingQuestionForConsent = nil
            onProviderNotice(.verbatim("\(reason) \(nextStep)"))
            await emitDeterministicReply(coordinator: coordinator, question: question, policy: policy)
        }
    }
}
