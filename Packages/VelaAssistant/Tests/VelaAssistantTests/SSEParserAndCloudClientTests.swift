import Foundation
import Testing
import VelaCore
@testable import VelaAssistant

private actor MockCloudByteStreamTransport: CloudByteStreamTransport {
    let statusCode: Int
    let chunks: [Data]
    let thrownError: Error?
    private(set) var capturedRequests: [URLRequest] = []

    init(statusCode: Int = 200, chunks: [Data] = [], thrownError: Error? = nil) {
        self.statusCode = statusCode
        self.chunks = chunks
        self.thrownError = thrownError
    }

    func streamBytes(for request: URLRequest) async throws -> (statusCode: Int, stream: AsyncThrowingStream<Data, Error>) {
        capturedRequests.append(request)
        if let thrownError {
            throw thrownError
        }
        let payloadChunks = chunks
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            for chunk in payloadChunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        return (statusCode, stream)
    }
}

private actor HangingCancellableTransport: CloudByteStreamTransport {
    private let firstChunk: Data
    private var terminationWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var didTerminate = false

    init(firstChunk: Data) {
        self.firstChunk = firstChunk
    }

    private func markTerminated() {
        didTerminate = true
        let waiters = terminationWaiters
        terminationWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func waitForTermination() async {
        if didTerminate { return }
        await withCheckedContinuation { continuation in
            terminationWaiters.append(continuation)
        }
    }

    func streamBytes(for request: URLRequest) async throws -> (statusCode: Int, stream: AsyncThrowingStream<Data, Error>) {
        let initial = firstChunk
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            continuation.yield(initial)
            continuation.onTermination = { _ in
                Task { await self.markTerminated() }
            }
        }
        return (200, stream)
    }
}

@Suite("SSE Line Parser, Keychain Cloud API Key Store & Cloud SSE Streaming Client")
struct SSEParserAndCloudClientTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

    private func makePreviewAndConsent(
        for provider: AssistantProviderDescriptor,
        accountScopeID: String? = "acct-1"
    ) throws -> (RedactedOutgoingPreview, CloudTransmissionConsent) {
        let host = try #require(provider.endpointURL?.host)
        var transcript = ConversationTranscript(accountScopeID: accountScopeID, title: "Reader")
        transcript.append(
            TranscriptMessage(
                branchID: transcript.activeBranchID,
                role: .user,
                content: "Explain why Reader failed to sign."
            )
        )
        let context = ContextBudgetManager().buildOutgoingContext(
            providerID: provider.id,
            systemInstructions: "You are Vela contextual assistant.",
            transcript: transcript,
            journal: TaskEvidenceJournal(currentGoal: "Inspect Reader signing failure")
        )
        let preview = RedactedOutgoingPreview.build(from: context, provider: provider, destinationHost: host)
        let consent = CloudTransmissionConsent(
            providerID: provider.id,
            approvedHost: host,
            accountScopeID: accountScopeID,
            approvedPreviewHash: preview.previewSHA256,
            includesAttachments: true,
            grantedAt: fixedDate
        )
        return (preview, consent)
    }

    private func preset(id: String) throws -> AssistantProviderDescriptor {
        try #require(AssistantProviderDescriptor.verifiedCloudPresets.first { $0.id == id })
    }

    // MARK: - SSELineParser Tests

    @Test("SSELineParser handles 1-byte splits across Arabic UTF-8, emoji, CRLF, multiline data, comments, and event resets")
    func sseLineParserSingleByteMultibyteAndWHATWGRules() {
        let rawSSE =
            "\u{FEFF}" +
            ": keepalive comment\r\n" +
            "\r\n" +
            "event: custom_delta\r\n" +
            "id: evt-1\r\n" +
            "data: مرحباً بالعالم 🚀\r\n" +
            "data:  second line keeps leading space\r\n" +
            "\r\n" +
            ": another comment\n" +
            "data:no-space-after-colon\n" +
            "data: line2\r" +
            "\r"

        let bytes = Data(rawSSE.utf8)
        var oneShotParser = SSELineParser()
        let oneShotEvents = oneShotParser.append(bytes) + oneShotParser.finish()

        // Feed strictly 1 byte at a time to exercise every UTF-8 and \r\n split boundary.
        var byteByByteParser = SSELineParser()
        var streamedEvents: [SSEEvent] = []
        for idx in 0..<bytes.count {
            streamedEvents.append(contentsOf: byteByByteParser.append(bytes.subdata(in: idx..<(idx + 1))))
        }
        streamedEvents.append(contentsOf: byteByByteParser.finish())

        #expect(streamedEvents == oneShotEvents)
        #expect(streamedEvents.count == 2)

        #expect(streamedEvents[0] == SSEEvent(
            event: "custom_delta",
            data: "مرحباً بالعالم 🚀\n second line keeps leading space",
            id: "evt-1"
        ))
        // `event` and `data` reset after dispatch; `id` persists per WHATWG rules.
        #expect(streamedEvents[1] == SSEEvent(
            event: nil,
            data: "no-space-after-colon\nline2",
            id: "evt-1"
        ))
    }

    // MARK: - CloudAPIKeyStore Tests

    @Test("CloudAPIKeyStore saves, loads, removes, persists index in host-only Keychain, and feeds RedactionGuard")
    func cloudAPIKeyStoreLifecycleHostBoundaryAndRedaction() async throws {
        let sharedStorage = InMemoryKeychainStorage()
        let store = CloudAPIKeyStore.inMemory(storage: sharedStorage)

        // Reject empty and whitespace-only API keys.
        await #expect(throws: CloudAPIKeyStoreError.emptyAPIKey) {
            try await store.saveAPIKey("   \n\t  ", forProviderID: "openai-responses")
        }
        await #expect(throws: CloudAPIKeyStoreError.emptyProviderID) {
            try await store.saveAPIKey("secret-123456", forProviderID: "   ")
        }

        // Trims outer whitespace when saving.
        let customNonStandardKey = "vela-custom-cloud-token-99887766"
        try await store.saveAPIKey("  \(customNonStandardKey)\n ", forProviderID: "openai-responses")
        try await store.saveAPIKey("anth-custom-secret-55443322", forProviderID: "anthropic-messages")

        #expect(try await store.loadAPIKey(forProviderID: "openai-responses") == customNonStandardKey)
        #expect(try await store.configuredProviderIDs() == ["openai-responses", "anthropic-messages"])

        // Verify all Keychain items are strictly `.hostOnly` under the default service.
        let storedKeys = await sharedStorage.allStoredKeys()
        #expect(!storedKeys.isEmpty)
        #expect(storedKeys.allSatisfy { $0.scope == .hostOnly && $0.service == CloudAPIKeyStore.defaultService })

        // Verify VelaLiveProcess role is fail-closed blocked from reading API keys.
        let extensionVault = KeychainVault(storage: sharedStorage, processRole: .liveProcessExtension)
        let extensionStore = CloudAPIKeyStore(vault: extensionVault)
        await #expect(throws: VelaError.self) {
            _ = try await extensionStore.loadAPIKey(forProviderID: "openai-responses")
        }

        // Fresh host store instance reading the same storage loads persisted index & secrets for redaction.
        let relaunchedStore = CloudAPIKeyStore.inMemory(storage: sharedStorage)
        let secrets = await relaunchedStore.allSecretsForRedaction()
        #expect(Set(secrets) == [customNonStandardKey, "anth-custom-secret-55443322"])

        // RedactionGuard scrubs stored custom secrets when passed into RedactionPolicy.customSecretTokens.
        let policy = RedactionPolicy(customSecretTokens: secrets)
        let rawReport = "Failed request using \(customNonStandardKey) and anth-custom-secret-55443322"
        let outcome = RedactionGuard.redact(rawReport, policy: policy)
        #expect(outcome.didRedact)
        #expect(outcome.appliedCategories.contains(.customSecret))
        #expect(!outcome.redactedText.contains(customNonStandardKey))
        #expect(!outcome.redactedText.contains("anth-custom-secret-55443322"))

        // Remove key and confirm it disappears from both lookup and redaction list.
        try await store.removeAPIKey(forProviderID: "openai-responses")
        #expect(try await store.loadAPIKey(forProviderID: "openai-responses") == nil)
        #expect(try await store.configuredProviderIDs() == ["anthropic-messages"])
        #expect(await store.allSecretsForRedaction() == ["anth-custom-secret-55443322"])
    }

    // MARK: - CloudSSEStreamingClient Request Building Tests

    @Test("CloudSSEStreamingClient builds verified OpenAI, Anthropic, and Gemini requests and enforces consent")
    func buildURLRequestAllThreeProvidersAndConsentGate() throws {
        let presets = AssistantProviderDescriptor.verifiedCloudPresets
        #expect(presets.count == 3)
        for descriptor in presets {
            let endpoint = try #require(descriptor.endpointURL)
            _ = try EndpointValidator.validateExternalHTTPS(endpoint)
        }

        let client = CloudSSEStreamingClient(transport: MockCloudByteStreamTransport())

        // 1. OpenAI Responses
        let openAI = try preset(id: "openai-responses")
        let (openAIPreview, openAIConsent) = try makePreviewAndConsent(for: openAI)
        let openAIHigh = try #require(openAI.supportedReasoningEfforts.first { $0.level == .high })
        let openAIReq = try client.buildURLRequest(for: CloudStreamingRequest(
            provider: openAI,
            redactedPreview: openAIPreview,
            consent: openAIConsent,
            systemPrompt: "System prompt",
            userPrompt: "User question",
            reasoningEffort: openAIHigh,
            apiKey: "sk-test-openai-key"
        ))
        #expect(openAIReq.httpMethod == "POST")
        #expect(openAIReq.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(openAIReq.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-openai-key")
        #expect(openAIReq.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        let openAIBodyData = try #require(openAIReq.httpBody)
        let openAIBody = try #require(JSONSerialization.jsonObject(with: openAIBodyData) as? [String: Any])
        #expect(openAIBody["model"] as? String == "gpt-4.1-mini")
        #expect(openAIBody["stream"] as? Bool == true)
        #expect(openAIBody["instructions"] as? String == "System prompt")
        #expect(openAIBody["input"] as? String == "User question")
        #expect((openAIBody["reasoning"] as? [String: Any])?["effort"] as? String == "high")

        // Omitting effort (or using `.auto`) omits `reasoning` from OpenAI payload.
        let openAIAutoReq = try client.buildURLRequest(for: CloudStreamingRequest(
            provider: openAI,
            redactedPreview: openAIPreview,
            consent: openAIConsent,
            systemPrompt: "System prompt",
            userPrompt: "User question",
            reasoningEffort: .auto,
            apiKey: "sk-test-openai-key"
        ))
        let openAIAutoBodyData = try #require(openAIAutoReq.httpBody)
        let openAIAutoBody = try #require(JSONSerialization.jsonObject(with: openAIAutoBodyData) as? [String: Any])
        #expect(openAIAutoBody["reasoning"] == nil)

        // 2. Anthropic Messages
        let anthropic = try preset(id: "anthropic-messages")
        let (anthPreview, anthConsent) = try makePreviewAndConsent(for: anthropic)
        let anthMax = try #require(anthropic.supportedReasoningEfforts.first { $0.level == .max })
        let anthReq = try client.buildURLRequest(for: CloudStreamingRequest(
            provider: anthropic,
            redactedPreview: anthPreview,
            consent: anthConsent,
            systemPrompt: "Anthropic system",
            userPrompt: "Diagnose profile",
            reasoningEffort: anthMax,
            apiKey: "sk-ant-test-key"
        ))
        #expect(anthReq.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test-key")
        #expect(anthReq.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let anthBodyData = try #require(anthReq.httpBody)
        let anthBody = try #require(JSONSerialization.jsonObject(with: anthBodyData) as? [String: Any])
        #expect(anthBody["model"] as? String == "claude-sonnet-4-5")
        #expect(anthBody["max_tokens"] as? Int == 2048)
        #expect(anthBody["stream"] as? Bool == true)
        #expect(anthBody["system"] as? String == "Anthropic system")
        #expect((anthBody["thinking"] as? [String: Any])?["type"] as? String == "adaptive")
        #expect((anthBody["output_config"] as? [String: Any])?["effort"] as? String == "max")

        // 3. Google Gemini — MUST use x-goog-api-key header ONLY, NEVER put key in URL!
        let gemini = try preset(id: "google-gemini")
        let (gemPreview, gemConsent) = try makePreviewAndConsent(for: gemini)
        let gemMedium = try #require(gemini.supportedReasoningEfforts.first { $0.level == .medium })
        let geminiSecret = "AIzaSyTestGeminiHeaderOnlyKey123456"
        let gemReq = try client.buildURLRequest(for: CloudStreamingRequest(
            provider: gemini,
            redactedPreview: gemPreview,
            consent: gemConsent,
            systemPrompt: "Gemini system",
            userPrompt: "Check entitlements",
            reasoningEffort: gemMedium,
            apiKey: geminiSecret
        ))
        let gemURLString = try #require(gemReq.url?.absoluteString)
        #expect(gemReq.value(forHTTPHeaderField: "x-goog-api-key") == geminiSecret)
        #expect(!gemURLString.contains(geminiSecret))
        #expect(!gemURLString.contains("key="))
        let gemBodyData = try #require(gemReq.httpBody)
        let gemBody = try #require(JSONSerialization.jsonObject(with: gemBodyData) as? [String: Any])
        let genConfig = try #require(gemBody["generationConfig"] as? [String: Any])
        let thinkingConfig = try #require(genConfig["thinkingConfig"] as? [String: Any])
        #expect(thinkingConfig["thinkingLevel"] as? String == "MEDIUM")

        // 4. Consent mismatch throws `.missingConsent`
        let tamperedConsent = CloudTransmissionConsent(
            providerID: openAI.id,
            approvedHost: "api.openai.com",
            accountScopeID: "acct-1",
            approvedPreviewHash: "deadbeef-wrong-hash",
            includesAttachments: true,
            grantedAt: fixedDate
        )
        #expect(throws: CloudStreamingError.missingConsent) {
            _ = try client.buildURLRequest(for: CloudStreamingRequest(
                provider: openAI,
                redactedPreview: openAIPreview,
                consent: tamperedConsent,
                systemPrompt: "System",
                userPrompt: "User",
                apiKey: "sk-test-openai-key"
            ))
        }
    }

    // MARK: - CloudSSEStreamingClient Streaming Tests

    @Test("CloudSSEStreamingClient decodes OpenAI, Anthropic (with thinking separation), and Gemini (skipping thought parts)")
    func streamAllThreeProviders() async throws {
        // 1. OpenAI Responses stream
        let openAI = try preset(id: "openai-responses")
        let (openAIPreview, openAIConsent) = try makePreviewAndConsent(for: openAI)
        let openAISSE =
            "event: response.output_text.delta\n" +
            "data: {\"type\":\"response.output_text.delta\",\"delta\":\"مرحباً \"}\n\n" +
            "event: response.output_text.delta\n" +
            "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Vela 🚀\"}\n\n" +
            "event: response.completed\n" +
            "data: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":14,\"output_tokens\":9}}}\n\n"
        let openAIClient = CloudSSEStreamingClient(
            transport: MockCloudByteStreamTransport(chunks: [
                Data(openAISSE.utf8.prefix(40)),
                Data(openAISSE.utf8.dropFirst(40)),
            ])
        )
        var openAIChunks: [CloudStreamChunk] = []
        for try await chunk in openAIClient.stream(CloudStreamingRequest(
            provider: openAI, redactedPreview: openAIPreview, consent: openAIConsent,
            systemPrompt: "Sys", userPrompt: "Hi", apiKey: "sk-test-1"
        )) {
            openAIChunks.append(chunk)
        }
        #expect(openAIChunks == [
            .textDelta("مرحباً "),
            .textDelta("Vela 🚀"),
            .usage(inputTokens: 14, outputTokens: 9),
            .completed,
        ])

        // 2. Anthropic Messages stream (thinking_delta -> statusNote, never leaks chain-of-thought into textDelta)
        let anthropic = try preset(id: "anthropic-messages")
        let (anthPreview, anthConsent) = try makePreviewAndConsent(for: anthropic)
        let anthSSE =
            "event: message_start\n" +
            "data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":21}}}\n\n" +
            "event: content_block_delta\n" +
            "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"private chain of thought\"}}\n\n" +
            "event: content_block_delta\n" +
            "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"Checked slots.\"}}\n\n" +
            "event: message_delta\n" +
            "data: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":11}}\n\n" +
            "event: message_stop\n" +
            "data: {\"type\":\"message_stop\"}\n\n"
        let anthClient = CloudSSEStreamingClient(
            transport: MockCloudByteStreamTransport(chunks: [Data(anthSSE.utf8)])
        )
        var anthChunks: [CloudStreamChunk] = []
        for try await chunk in anthClient.stream(CloudStreamingRequest(
            provider: anthropic, redactedPreview: anthPreview, consent: anthConsent,
            systemPrompt: "Sys", userPrompt: "Hi", apiKey: "sk-ant-1"
        )) {
            anthChunks.append(chunk)
        }
        #expect(anthChunks == [
            .statusNote("Reasoning…"),
            .textDelta("Checked slots."),
            .usage(inputTokens: 21, outputTokens: 11),
            .completed,
        ])

        // 3. Google Gemini stream (skips `thought: true` parts from `.textDelta` and completes at EOF)
        let gemini = try preset(id: "google-gemini")
        let (gemPreview, gemConsent) = try makePreviewAndConsent(for: gemini)
        let gemSSE =
            "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"internal hidden reasoning\",\"thought\":true},{\"text\":\"Visible Gemini answer\"}]}}],\"usageMetadata\":{\"promptTokenCount\":30,\"candidatesTokenCount\":18}}\n\n"
        let gemClient = CloudSSEStreamingClient(
            transport: MockCloudByteStreamTransport(chunks: [Data(gemSSE.utf8)])
        )
        var gemChunks: [CloudStreamChunk] = []
        for try await chunk in gemClient.stream(CloudStreamingRequest(
            provider: gemini, redactedPreview: gemPreview, consent: gemConsent,
            systemPrompt: "Sys", userPrompt: "Hi", apiKey: "AIzaSyHeaderOnly12345"
        )) {
            gemChunks.append(chunk)
        }
        #expect(gemChunks == [
            .statusNote("Reasoning…"),
            .textDelta("Visible Gemini answer"),
            .usage(inputTokens: 30, outputTokens: 18),
            .completed,
        ])
    }

    @Test("CloudSSEStreamingClient surfaces HTTP 401 with redacted body and cancels cleanly on Task cancellation")
    func http401AndTaskCancellation() async throws {
        let openAI = try preset(id: "openai-responses")
        let (preview, consent) = try makePreviewAndConsent(for: openAI)
        let secretKey = "custom-echoed-secret-key-401"

        // 1. HTTP 401 error redacts any echoed secret in response body.
        let errorTransport = MockCloudByteStreamTransport(
            statusCode: 401,
            chunks: [Data("{\"error\":{\"message\":\"Invalid key \(secretKey)\"}}".utf8)]
        )
        let errorClient = CloudSSEStreamingClient(transport: errorTransport)
        do {
            for try await _ in errorClient.stream(CloudStreamingRequest(
                provider: openAI, redactedPreview: preview, consent: consent,
                systemPrompt: "Sys", userPrompt: "Hi", apiKey: secretKey
            )) {
                Issue.record("Expected HTTP 401 failure without yielding chunks")
            }
            Issue.record("Expected CloudStreamingError.httpError(401)")
        } catch let error as CloudStreamingError {
            guard case .httpError(let statusCode, let message) = error else {
                Issue.record("Unexpected CloudStreamingError: \(error)")
                return
            }
            #expect(statusCode == 401)
            #expect(message?.contains(secretKey) == false)
            #expect(message?.contains("[REDACTED_SECRET]") == true)
        }

        // 2. Cancelling the consuming Task terminates the underlying byte stream cleanly.
        let firstEvent = Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"Start\"}\n\n".utf8)
        let hangingTransport = HangingCancellableTransport(firstChunk: firstEvent)
        let cancellableClient = CloudSSEStreamingClient(transport: hangingTransport)
        let (firstChunkSignal, firstChunkContinuation) = AsyncStream.makeStream(of: Void.self)

        let streamTask = Task { () -> [CloudStreamChunk] in
            var received: [CloudStreamChunk] = []
            do {
                for try await chunk in cancellableClient.stream(CloudStreamingRequest(
                    provider: openAI, redactedPreview: preview, consent: consent,
                    systemPrompt: "Sys", userPrompt: "Hi", apiKey: secretKey
                )) {
                    received.append(chunk)
                    if received.count == 1 {
                        firstChunkContinuation.yield(())
                        firstChunkContinuation.finish()
                    }
                }
            } catch {}
            return received
        }

        for await _ in firstChunkSignal {}
        streamTask.cancel()

        let collected = await streamTask.value
        #expect(collected == [.textDelta("Start")])
        await hangingTransport.waitForTermination()
        #expect(await hangingTransport.didTerminate)

        // 3. Underlying transport CancellationError surfaces as `CloudStreamingError.cancelled`.
        let cancelledTransport = MockCloudByteStreamTransport(thrownError: CancellationError())
        let cancelledClient = CloudSSEStreamingClient(transport: cancelledTransport)
        do {
            for try await _ in cancelledClient.stream(CloudStreamingRequest(
                provider: openAI, redactedPreview: preview, consent: consent,
                systemPrompt: "Sys", userPrompt: "Hi", apiKey: secretKey
            )) {
                Issue.record("Expected cancellation error")
            }
            Issue.record("Expected CloudStreamingError.cancelled")
        } catch let error as CloudStreamingError {
            #expect(error == .cancelled)
        }
    }
}
