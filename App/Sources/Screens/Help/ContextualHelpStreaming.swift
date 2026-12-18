import Foundation
import VelaAssistant
import VelaCore

/// Streaming execution and error-mapping companion for `ContextualHelpDriver`.
extension ContextualHelpDriver {
    func emitDeterministicReply(
        coordinator: VelaAppCoordinator,
        question: String,
        policy: RedactionPolicy
    ) async {
        let context = currentHelpContext(coordinator: coordinator, question: question)
        let input = await coordinator.makeLiveHelpDiagnosticInput(for: context, redactionPolicy: policy)
        let answer = coordinator.diagnosticsEngine.diagnose(input)
        coordinator.help.deterministicAnswer = answer
        coordinator.help.currentContextFingerprint = answer.contextFingerprint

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
        try? await coordinator.providerRouter.storeThread(buildTranscriptSnapshot(coordinator: coordinator))
    }

    func streamCloudReply(
        provider: AssistantProviderDescriptor,
        preview: RedactedOutgoingPreview,
        consent: CloudTransmissionConsent,
        outgoing: OutgoingModelContext,
        effort: ReasoningEffortOption,
        apiKey: String,
        policy: RedactionPolicy,
        coordinator: VelaAppCoordinator
    ) async {
        let threadID = coordinator.help.threadID
        let requestID = await coordinator.providerRouter.beginStreamingRequest(threadID: threadID)
        let messageID = UUID()
        var engine = StreamingMarkdownEngine()
        var didReceiveCompleted = false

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

        let request = CloudStreamingRequest(
            provider: provider,
            redactedPreview: preview,
            consent: consent,
            systemPrompt: RedactionGuard.redactString(outgoing.systemInstructions, policy: policy),
            userPrompt: composeRedactedCloudPrompt(from: outgoing, policy: policy),
            reasoningEffort: effort,
            apiKey: apiKey
        )

        do {
            for try await chunk in cloudStreamingClient.stream(request) {
                if Task.isCancelled { break }
                switch chunk {
                case .textDelta(let delta):
                    setActiveStatusNote(nil)
                    let accepted = await coordinator.providerRouter.acceptStreamDelta(
                        requestID: requestID,
                        threadID: threadID,
                        delta: delta
                    )
                    guard accepted else { break }
                    engine.append(delta)
                    updateStreamingMessage(
                        coordinator: coordinator,
                        id: messageID,
                        engine: engine,
                        isStreaming: true,
                        interrupted: false
                    )
                    coordinator.help.streamState = .streaming(requestID: requestID, partialText: engine.rawSource)

                case .statusNote(let note):
                    // Surface subtle reasoning status without ever appending raw chain-of-thought.
                    setActiveStatusNote(note)

                case .usage(let inputTokens, let outputTokens):
                    setLastTokenUsage(CloudTokenUsage(inputTokens: inputTokens, outputTokens: outputTokens))

                case .completed:
                    didReceiveCompleted = true
                }
            }

            engine.finish()
            setActiveStatusNote(nil)
            if Task.isCancelled {
                await coordinator.providerRouter.stopGeneration(threadID: threadID)
                updateStreamingMessage(
                    coordinator: coordinator, id: messageID, engine: engine, isStreaming: false, interrupted: true
                )
            } else if !didReceiveCompleted && engine.rawSource.isEmpty {
                await coordinator.providerRouter.markConnectionDropped(
                    requestID: requestID,
                    threadID: threadID,
                    reason: "The cloud connection closed before a response completed.",
                    canContinue: false
                )
                updateStreamingMessage(
                    coordinator: coordinator, id: messageID, engine: engine, isStreaming: false, interrupted: true
                )
            } else {
                let completed = await coordinator.providerRouter.completeRequest(requestID: requestID, threadID: threadID)
                updateStreamingMessage(
                    coordinator: coordinator, id: messageID, engine: engine, isStreaming: false, interrupted: !completed
                )
            }
            coordinator.help.streamState = await coordinator.providerRouter.streamState(forThread: threadID)
            try? await coordinator.providerRouter.storeThread(buildTranscriptSnapshot(coordinator: coordinator))
        } catch {
            engine.finish()
            setActiveStatusNote(nil)
            if Task.isCancelled || (error as? CloudStreamingError) == .cancelled {
                await coordinator.providerRouter.stopGeneration(threadID: threadID)
            } else {
                let reason = describeCloudError(error, policy: policy)
                await coordinator.providerRouter.markConnectionDropped(
                    requestID: requestID,
                    threadID: threadID,
                    reason: reason,
                    canContinue: false
                )
            }
            updateStreamingMessage(
                coordinator: coordinator, id: messageID, engine: engine, isStreaming: false, interrupted: true
            )
            coordinator.help.streamState = await coordinator.providerRouter.streamState(forThread: threadID)
            try? await coordinator.providerRouter.storeThread(buildTranscriptSnapshot(coordinator: coordinator))
        }
    }

    func streamOnDeviceReply(
        coordinator: VelaAppCoordinator,
        question: String,
        policy: RedactionPolicy
    ) async {
        let threadID = coordinator.help.threadID
        let requestID = await coordinator.providerRouter.beginStreamingRequest(threadID: threadID)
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
                let accepted = await coordinator.providerRouter.acceptStreamDelta(
                    requestID: requestID,
                    threadID: threadID,
                    delta: delta
                )
                guard accepted else { break }
                engine.append(delta)
                updateStreamingMessage(
                    coordinator: coordinator, id: messageID, engine: engine, isStreaming: true, interrupted: false
                )
                coordinator.help.streamState = .streaming(requestID: requestID, partialText: engine.rawSource)
            }
            engine.finish()
            if Task.isCancelled {
                await coordinator.providerRouter.stopGeneration(threadID: threadID)
                updateStreamingMessage(
                    coordinator: coordinator, id: messageID, engine: engine, isStreaming: false, interrupted: true
                )
            } else {
                let completed = await coordinator.providerRouter.completeRequest(requestID: requestID, threadID: threadID)
                updateStreamingMessage(
                    coordinator: coordinator, id: messageID, engine: engine, isStreaming: false, interrupted: !completed
                )
            }
            coordinator.help.streamState = await coordinator.providerRouter.streamState(forThread: threadID)
            try? await coordinator.providerRouter.storeThread(buildTranscriptSnapshot(coordinator: coordinator))
        } catch {
            engine.finish()
            let reason = RedactionGuard.redactString(error.localizedDescription, policy: policy)
            await coordinator.providerRouter.markConnectionDropped(
                requestID: requestID,
                threadID: threadID,
                reason: reason,
                canContinue: false
            )
            updateStreamingMessage(
                coordinator: coordinator, id: messageID, engine: engine, isStreaming: false, interrupted: true
            )
            coordinator.help.streamState = await coordinator.providerRouter.streamState(forThread: threadID)
            try? await coordinator.providerRouter.storeThread(buildTranscriptSnapshot(coordinator: coordinator))
        }
    }

    private func composeRedactedCloudPrompt(from outgoing: OutgoingModelContext, policy: RedactionPolicy) -> String {
        var sections: [String] = []
        if let handoff = outgoing.handoffSummary, !handoff.isEmpty {
            sections.append("Verified Diagnostic Context:\n\(handoff)")
        }
        let turns = outgoing.messages.map { "[\($0.role.rawValue)] \($0.content)" }
        if !turns.isEmpty {
            sections.append(turns.joined(separator: "\n\n"))
        }
        return RedactionGuard.redactString(sections.joined(separator: "\n\n"), policy: policy)
    }

    private func describeCloudError(_ error: Error, policy: RedactionPolicy) -> String {
        if let cloudError = error as? CloudStreamingError {
            switch cloudError {
            case .missingConsent:
                return "Cloud transmission consent could not be verified."
            case .missingAPIKey:
                return "No saved API key was found for this cloud provider."
            case .unsupportedProtocol:
                return "This cloud provider protocol is not supported."
            case .invalidEndpoint(let detail):
                return RedactionGuard.redactString(detail, policy: policy)
            case .redirectBlocked:
                return "Blocked an unapproved server redirect to protect your credentials."
            case .httpError(let statusCode, let message):
                if statusCode == 401 || statusCode == 403 {
                    return "Authentication failed (HTTP \(statusCode)). Check your saved API key."
                }
                if statusCode == 429 {
                    return "Provider rate limit reached (HTTP 429). Wait a moment and retry."
                }
                if let message, !message.isEmpty {
                    return "Cloud request failed (HTTP \(statusCode)): \(RedactionGuard.redactString(message, policy: policy))"
                }
                return "Cloud request failed (HTTP \(statusCode))."
            case .cancelled:
                return "Generation was stopped."
            case .transportFailure(let detail):
                return RedactionGuard.redactString(detail, policy: policy)
            }
        }
        return RedactionGuard.redactString(error.localizedDescription, policy: policy)
    }

    private func updateStreamingMessage(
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
