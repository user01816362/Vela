import Foundation
import Testing
import VelaCore
@testable import VelaAssistant

private struct MockAppleAvailabilityProvider: AppleOnDeviceAvailabilityProviding {
    let availability: AppleOnDeviceAvailability

    func checkAvailability(locale: Locale) -> AppleOnDeviceAvailability {
        availability
    }
}

@Suite("Model Provider Router · Effort Deduplication, Consent, Switching & Account Isolation")
struct ModelProviderRouterTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeSampleOutgoingContext(accountID: String? = "acct-1", providerID: String = "cloud-1") -> OutgoingModelContext {
        var transcript = ConversationTranscript(accountScopeID: accountID, title: "Reader")
        transcript.append(TranscriptMessage(branchID: transcript.activeBranchID, role: .user, content: "Why did Reader fail?"))
        return ContextBudgetManager().buildOutgoingContext(
            providerID: providerID,
            systemInstructions: "Vela contextual assistant.",
            transcript: transcript,
            journal: TaskEvidenceJournal(currentGoal: "Inspect Reader failure")
        )
    }

    @Test("Effort deduplication NEVER maps .high and .max to the same wire setting and defaults to .auto")
    func effortDeduplicationAndUnsupportedFallback() {
        let provider = AssistantProviderDescriptor(
            id: "cloud-test",
            displayName: "Validated Cloud",
            executionLocation: .optInCloud(host: "api.example.com"),
            endpointURL: URL(string: "https://api.example.com/v1/responses"),
            modelIdentifier: "model-v1",
            supportedReasoningEfforts: [
                .auto,
                ReasoningEffortOption(level: .low, displayName: "Low", wireValue: "low", increasesLatencyOrCost: false),
                ReasoningEffortOption(level: .high, displayName: "High", wireValue: "high", increasesLatencyOrCost: true),
                // Duplicate alias mapping `.max` to `"high"` MUST be stripped!
                ReasoningEffortOption(level: .max, displayName: "Max", wireValue: "high", increasesLatencyOrCost: true),
            ],
            retentionPolicySummary: "Zero retention enabled.",
            lastVerifiedDate: fixedDate
        )

        #expect(provider.defaultReasoningEffort.level == .auto)
        #expect(provider.supportedReasoningEfforts.map(\.level) == [.auto, .low, .high])
        #expect(!provider.supportedReasoningEfforts.contains { $0.level == .max })

        // Requesting unsupported `.max` falls back honestly without inventing a fake setting.
        let resolution = provider.resolveEffort(.max)
        #expect(resolution.didFallback)
        #expect(resolution.effective.level == .auto)
        #expect(resolution.notice?.contains("not supported") == true)
    }

    @Test("Local Apple on-device unavailable falls back to Offline Deterministic, NEVER silently to cloud")
    func localUnavailableNeverSilentlyFallsBackToCloud() async {
        let unavailableRouter = ModelProviderRouter(
            availabilityProvider: MockAppleAvailabilityProvider(availability: .unavailableAppleIntelligenceDisabled),
            initialAccountID: "acct-1"
        )
        let cloudProvider = AssistantProviderDescriptor(
            id: "cloud-1",
            displayName: "Opt-In Cloud",
            executionLocation: .optInCloud(host: "api.example.com"),
            endpointURL: URL(string: "https://api.example.com/v1/responses"),
            modelIdentifier: "cloud-model",
            retentionPolicySummary: "30 days",
            lastVerifiedDate: fixedDate
        )
        await unavailableRouter.registerProvider(cloudProvider)

        let context = makeSampleOutgoingContext(accountID: "acct-1", providerID: "apple.foundationmodels.ondevice")
        let decision = await unavailableRouter.prepareRoute(
            for: context,
            providerID: "apple.foundationmodels.ondevice"
        )

        guard case .offlineDeterministic(let fallbackProvider, let notice) = decision else {
            Issue.record("Expected offlineDeterministic fallback when local model unavailable")
            return
        }
        #expect(fallbackProvider.executionLocation == .offlineDeterministic)
        #expect(!fallbackProvider.executionLocation.isCloud)
        #expect(notice?.contains("Apple Intelligence") == true)

        // When available, returns readyLocalOnDevice with actual context size.
        let availableRouter = ModelProviderRouter(
            availabilityProvider: MockAppleAvailabilityProvider(availability: .available(contextWindowTokens: 8_192)),
            initialAccountID: "acct-1"
        )
        let readyDecision = await availableRouter.prepareRoute(
            for: context,
            providerID: "apple.foundationmodels.ondevice"
        )
        guard case .readyLocalOnDevice(let localProvider, _) = readyDecision else {
            Issue.record("Expected readyLocalOnDevice when model available")
            return
        }
        #expect(localProvider.contextWindowTokens == 8_192)
        #expect(!localProvider.supportsToolCalling)
    }

    @Test("Opt-in cloud requires explicit consent matching redacted preview hash and validates HTTPS/SSRF")
    func optInCloudRequiresConsentAndEndpointValidation() async throws {
        let router = ModelProviderRouter(initialAccountID: "acct-1")
        let validCloud = AssistantProviderDescriptor(
            id: "cloud-valid",
            displayName: "Validated Cloud",
            executionLocation: .optInCloud(host: "api.example.com"),
            endpointURL: URL(string: "https://api.example.com/v1/responses"),
            modelIdentifier: "model-1",
            retentionPolicySummary: "Provider retains logs for 30 days.",
            lastVerifiedDate: fixedDate
        )
        let ssrfCloud = AssistantProviderDescriptor(
            id: "cloud-ssrf",
            displayName: "Local SSRF",
            executionLocation: .optInCloud(host: "127.0.0.1"),
            endpointURL: URL(string: "https://127.0.0.1/v1/responses"),
            modelIdentifier: "model-ssrf",
            retentionPolicySummary: "None",
            lastVerifiedDate: fixedDate
        )
        let mismatchedHostCloud = AssistantProviderDescriptor(
            id: "cloud-mismatch",
            displayName: "Mismatched Host",
            executionLocation: .optInCloud(host: "api.example.com"),
            endpointURL: URL(string: "https://evil.example.net/v1/responses"),
            modelIdentifier: "model-x",
            retentionPolicySummary: "None",
            lastVerifiedDate: fixedDate
        )
        await router.registerProvider(validCloud)
        await router.registerProvider(ssrfCloud)
        await router.registerProvider(mismatchedHostCloud)

        let context = makeSampleOutgoingContext(accountID: "acct-1", providerID: "cloud-valid")

        // 1. Without consent -> returns requiresCloudConsent with redacted preview.
        let unconsented = await router.prepareRoute(for: context, providerID: "cloud-valid", cloudConsent: nil)
        guard case .requiresCloudConsent(_, let preview) = unconsented else {
            Issue.record("Expected requiresCloudConsent")
            return
        }
        #expect(preview.destinationHost == "api.example.com")

        // 2. With matching consent -> readyOptInCloud.
        let consent = CloudTransmissionConsent(
            providerID: "cloud-valid",
            approvedHost: "api.example.com",
            accountScopeID: "acct-1",
            approvedPreviewHash: preview.previewSHA256,
            includesAttachments: true,
            grantedAt: fixedDate
        )
        let approved = await router.prepareRoute(for: context, providerID: "cloud-valid", cloudConsent: consent)
        guard case .readyOptInCloud(_, let endpoint, _, _) = approved else {
            Issue.record("Expected readyOptInCloud after matching consent")
            return
        }
        #expect(endpoint.host == "api.example.com")

        // 3. SSRF loopback & mismatched host are blocked; credentials never forwarded.
        let ssrfDecision = await router.prepareRoute(for: context, providerID: "cloud-ssrf", cloudConsent: consent)
        guard case .blocked = ssrfDecision else {
            Issue.record("Expected SSRF cloud endpoint to be blocked")
            return
        }
        let mismatchDecision = await router.prepareRoute(for: context, providerID: "cloud-mismatch", cloudConsent: consent)
        guard case .blocked(let reason, _, _) = mismatchDecision else {
            Issue.record("Expected mismatched host endpoint to be blocked")
            return
        }
        #expect(reason.contains("Credentials will not be forwarded"))

        // Cross-origin redirect strips credentials and blocks unapproved host.
        let originalURL = try #require(URL(string: "https://api.example.com/v1/responses"))
        let redirectURL = try #require(URL(string: "https://other.example.org/v1/responses"))
        let redirect = ModelProviderRouter.validateRedirectForCredentials(
            from: originalURL,
            to: redirectURL,
            approvedHost: "api.example.com"
        )
        #expect(!redirect.allowed)
        #expect(redirect.stripCredentials)
    }

    @Test("Provider switch preserves draft, builds portable-facts handoff, clears continuation & pending auths, and isolates accounts")
    func providerSwitchAndAccountIsolation() async throws {
        let router = ModelProviderRouter(initialAccountID: "acct-A")
        let cloud = AssistantProviderDescriptor(
            id: "cloud-1",
            displayName: "Validated Cloud",
            executionLocation: .optInCloud(host: "api.example.com"),
            endpointURL: URL(string: "https://api.example.com/v1/responses"),
            modelIdentifier: "model-1",
            retentionPolicySummary: "Retained 30 days.",
            lastVerifiedDate: fixedDate
        )
        await router.registerProvider(cloud)

        let threadA = ConversationTranscript(accountScopeID: "acct-A", title: "Account A Thread")
        try await router.storeThread(threadA)
        await router.saveDraft("Keep this unsent draft", forThread: threadA.threadID)
        await router.setContinuationToken("opaque-resp-token-123", forThread: threadA.threadID)
        await router.recordPendingAuthorization("auth-1", forThread: threadA.threadID)

        let journal = TaskEvidenceJournal(
            currentGoal: "Check Reader expiry",
            verifiedFacts: [
                VerifiedFact(id: "f1", category: "signing", statement: "Profile expires for alice@example.com", evidenceSource: "SigningEngine", isPortableAcrossProviders: true),
                VerifiedFact(id: "f2", category: "internal", statement: "Provider-local opaque token", evidenceSource: "Provider", isPortableAcrossProviders: false),
            ]
        )

        let handoff = try await router.switchProvider(
            to: "cloud-1",
            threadID: threadA.threadID,
            journal: journal
        )
        #expect(handoff.preservedDraftText == "Keep this unsent draft")
        #expect(handoff.discardedContinuationState)
        #expect(handoff.invalidatedPendingAuthorizations)
        #expect(handoff.requiresAttachmentReconfirmation)
        #expect(handoff.portableFacts.count == 1)
        #expect(!handoff.portableFacts[0].statement.contains("alice@example.com"))
        #expect(await router.continuationToken(forThread: threadA.threadID) == nil)
        #expect(await router.pendingAuthorizations(forThread: threadA.threadID).isEmpty)

        // Switching accounts hides Account A's thread and rejects cross-account reads.
        await router.setActiveAccount("acct-B")
        #expect(await router.threadsForActiveAccount().isEmpty)
        await #expect(throws: ProviderRoutingError.accountScopeMismatch(expected: "acct-B", actual: "acct-A")) {
            _ = try await router.thread(id: threadA.threadID)
        }
    }

    @Test("Connection drop marks interrupted, late completion after Stop is ignored, and partial output blocks silent switch")
    func streamingDisconnectStopAndLateCompletionGuards() async throws {
        let router = ModelProviderRouter(initialAccountID: "acct-1")
        let threadID = UUID()

        let req1 = await router.beginStreamingRequest(threadID: threadID)
        #expect(await router.acceptStreamDelta(requestID: req1, threadID: threadID, delta: "Partial answer"))
        await router.stopGeneration(threadID: threadID)

        // Late delta and late completion for obsolete req1 MUST be ignored.
        #expect(await router.acceptStreamDelta(requestID: req1, threadID: threadID, delta: " late chunk") == false)
        #expect(await router.completeRequest(requestID: req1, threadID: threadID) == false)
        guard case .cancelled(let cancelledID, let preserved) = await router.streamState(forThread: threadID) else {
            Issue.record("Expected cancelled state preserving partial output")
            return
        }
        #expect(cancelledID == req1)
        #expect(preserved == "Partial answer")

        // Connection drop on req2 marks `.interrupted`, NOT completed.
        let req2 = await router.beginStreamingRequest(threadID: threadID)
        #expect(await router.acceptStreamDelta(requestID: req2, threadID: threadID, delta: "Halfway"))
        await router.markConnectionDropped(requestID: req2, threadID: threadID, reason: "Network lost", canContinue: false)
        guard case .interrupted(_, let partial, let canRetry, let canContinue, _) = await router.streamState(forThread: threadID) else {
            Issue.record("Expected interrupted state")
            return
        }
        #expect(partial == "Halfway")
        #expect(canRetry)
        #expect(!canContinue)

        // Silent provider switch after partial output throws unless explicitly approved.
        await #expect(throws: ProviderRoutingError.explicitApprovalRequiredAfterPartialOutput) {
            _ = try await router.switchProvider(
                to: "apple.foundationmodels.ondevice",
                threadID: threadID,
                journal: TaskEvidenceJournal(),
                explicitApprovalAfterPartialOutput: false
            )
        }
    }
}
