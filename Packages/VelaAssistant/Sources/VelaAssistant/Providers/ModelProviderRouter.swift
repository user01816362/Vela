import Foundation
import VelaCore

/// Routes assistant turns across Offline Deterministic, Apple On-Device, and validated
/// opt-in Cloud providers with strict consent, no silent local-to-cloud fallback,
/// distinct effort validation, account-scoped thread isolation, and streaming lifecycle guards.
public actor ModelProviderRouter {
    private var providersByID: [String: AssistantProviderDescriptor]
    public private(set) var activeProviderID: String
    public private(set) var selectedReasoningEffort: ReasoningEffortLevel = .auto
    public private(set) var activeAccountID: String?

    private let availabilityProvider: any AppleOnDeviceAvailabilityProviding
    private var threadsByID: [UUID: ConversationTranscript] = [:]
    private var draftsByThreadID: [UUID: String] = [:]
    private var continuationTokensByThreadID: [UUID: String] = [:]
    private var pendingAuthorizationsByThreadID: [UUID: Set<String>] = [:]
    private var streamStateByThreadID: [UUID: StreamLifecycleState] = [:]
    private var obsoleteRequestIDs: Set<UUID> = []

    public init(
        availabilityProvider: any AppleOnDeviceAvailabilityProviding = SystemAppleOnDeviceAvailabilityProvider(),
        initialAccountID: String? = nil,
        providers: [AssistantProviderDescriptor]? = nil
    ) {
        self.availabilityProvider = availabilityProvider
        self.activeAccountID = initialAccountID
        let offline = AssistantProviderDescriptor.offlineDeterministicPreset()
        let apple = AssistantProviderDescriptor.appleOnDevicePreset()
        let initialList = providers ?? [offline, apple]
        var map: [String: AssistantProviderDescriptor] = [:]
        for item in initialList {
            map[item.id] = item
        }
        if map[offline.id] == nil {
            map[offline.id] = offline
        }
        self.providersByID = map
        self.activeProviderID = offline.id
    }

    public func registerProvider(_ descriptor: AssistantProviderDescriptor) {
        providersByID[descriptor.id] = descriptor
    }

    public func availableProviders() -> [AssistantProviderDescriptor] {
        providersByID.values.sorted { lhs, rhs in
            if lhs.executionLocation == .offlineDeterministic { return true }
            if rhs.executionLocation == .offlineDeterministic { return false }
            return lhs.displayName < rhs.displayName
        }
    }

    public func provider(id: String) -> AssistantProviderDescriptor? {
        providersByID[id]
    }

    /// Changing reasoning effort affects the next request only; never mutates an active request.
    public func setReasoningEffort(_ level: ReasoningEffortLevel) {
        selectedReasoningEffort = level
    }

    public func setActiveAccount(_ accountID: String?) {
        activeAccountID = accountID
    }

    public func storeThread(_ transcript: ConversationTranscript) throws {
        guard transcript.accountScopeID == activeAccountID else {
            throw ProviderRoutingError.accountScopeMismatch(
                expected: activeAccountID,
                actual: transcript.accountScopeID
            )
        }
        threadsByID[transcript.threadID] = transcript
    }

    public func threadsForActiveAccount() -> [ConversationTranscript] {
        threadsByID.values
            .filter { $0.accountScopeID == activeAccountID }
            .sorted { $0.threadID.uuidString < $1.threadID.uuidString }
    }

    public func thread(id: UUID) throws -> ConversationTranscript? {
        guard let existing = threadsByID[id] else { return nil }
        guard existing.accountScopeID == activeAccountID else {
            throw ProviderRoutingError.accountScopeMismatch(
                expected: activeAccountID,
                actual: existing.accountScopeID
            )
        }
        return existing
    }

    public func saveDraft(_ draft: String, forThread threadID: UUID) {
        draftsByThreadID[threadID] = draft
    }

    public func draft(forThread threadID: UUID) -> String {
        draftsByThreadID[threadID] ?? ""
    }

    public func setContinuationToken(_ token: String?, forThread threadID: UUID) {
        continuationTokensByThreadID[threadID] = token
    }

    public func continuationToken(forThread threadID: UUID) -> String? {
        continuationTokensByThreadID[threadID]
    }

    public func recordPendingAuthorization(_ authID: String, forThread threadID: UUID) {
        pendingAuthorizationsByThreadID[threadID, default: []].insert(authID)
    }

    public func pendingAuthorizations(forThread threadID: UUID) -> Set<String> {
        pendingAuthorizationsByThreadID[threadID] ?? []
    }

    /// Evaluates routing without ever performing silent local-to-cloud fallback or
    /// forwarding credentials to an unapproved host.
    public func prepareRoute(
        for context: OutgoingModelContext,
        providerID: String? = nil,
        cloudConsent: CloudTransmissionConsent? = nil,
        locale: Locale = .current
    ) -> ProviderRouteDecision {
        let offline = offlineProvider()
        let chosenID = providerID ?? activeProviderID
        guard let provider = providersByID[chosenID] else {
            return .blocked(
                reason: "Provider '\(chosenID)' is not registered.",
                fallbackProvider: offline,
                nextStep: "Choose an available provider or continue with Offline Diagnostics."
            )
        }

        if context.accountScopeID != activeAccountID {
            return .blocked(
                reason: "Conversation account scope does not match the active account.",
                fallbackProvider: offline,
                nextStep: "Switch back to the originating account or start a fresh thread."
            )
        }

        switch provider.executionLocation {
        case .offlineDeterministic:
            return .offlineDeterministic(provider: provider, notice: nil)

        case .appleOnDevice:
            let availability = availabilityProvider.checkAvailability(locale: locale)
            switch availability {
            case .available(let windowTokens):
                let refreshed = AssistantProviderDescriptor.appleOnDevicePreset(
                    contextWindowTokens: windowTokens,
                    verifiedDate: provider.lastVerifiedDate
                )
                let effort = refreshed.resolveEffort(selectedReasoningEffort)
                return .readyLocalOnDevice(provider: refreshed, effort: effort)
            default:
                // Strict rule: NEVER silently fall back from local on-device to a cloud provider.
                return .offlineDeterministic(
                    provider: offline,
                    notice: "\(availability.userFacingStatus) \(availability.nextStepGuidance)"
                )
            }

        case .optInCloud(let expectedHost):
            guard let endpointURL = provider.endpointURL else {
                return .blocked(
                    reason: "Cloud provider '\(provider.displayName)' has no configured HTTPS endpoint.",
                    fallbackProvider: offline,
                    nextStep: "Configure a validated HTTPS endpoint or use Offline Diagnostics."
                )
            }
            let validated: ValidatedEndpoint
            do {
                validated = try EndpointValidator.validateExternalHTTPS(endpointURL)
            } catch {
                return .blocked(
                    reason: "Cloud endpoint failed HTTPS/SSRF validation: \(error.localizedDescription)",
                    fallbackProvider: offline,
                    nextStep: "Use a public HTTPS endpoint or continue with Offline Diagnostics."
                )
            }
            guard validated.host == expectedHost.lowercased() else {
                return .blocked(
                    reason: "Endpoint host '\(validated.host)' does not match configured host '\(expectedHost)'. Credentials will not be forwarded.",
                    fallbackProvider: offline,
                    nextStep: "Verify the provider endpoint host before retrying."
                )
            }

            let preview = RedactedOutgoingPreview.build(
                from: context,
                provider: provider,
                destinationHost: validated.host
            )
            guard let consent = cloudConsent, consent.satisfies(preview) else {
                return .requiresCloudConsent(provider: provider, preview: preview)
            }

            let effort = provider.resolveEffort(selectedReasoningEffort)
            return .readyOptInCloud(
                provider: provider,
                validatedEndpoint: validated,
                effort: effort,
                consent: consent
            )
        }
    }

    public static func validateRedirectForCredentials(
        from originalURL: URL,
        to destinationURL: URL,
        approvedHost: String
    ) -> RedirectDecision {
        EndpointValidator.evaluateRedirect(
            from: originalURL,
            to: destinationURL,
            approvedHosts: [approvedHost.lowercased()]
        )
    }

    /// Switches providers cleanly: builds portable-facts-only handoff, discards incompatible
    /// continuation state, invalidates pending authorizations, requires upload reconfirmation,
    /// preserves the user's draft, and blocks silent switching after partial output.
    public func switchProvider(
        to newProviderID: String,
        threadID: UUID,
        journal: TaskEvidenceJournal,
        explicitApprovalAfterPartialOutput: Bool = false,
        policy: RedactionPolicy = RedactionPolicy()
    ) throws -> ProviderSwitchHandoff {
        guard let target = providersByID[newProviderID] else {
            throw ProviderRoutingError.providerNotRegistered(newProviderID)
        }
        if let state = streamStateByThreadID[threadID],
           state.hasPartialOutput && !explicitApprovalAfterPartialOutput {
            throw ProviderRoutingError.explicitApprovalRequiredAfterPartialOutput
        }

        let previousID = activeProviderID
        activeProviderID = newProviderID
        let discardedContinuation = continuationTokensByThreadID.removeValue(forKey: threadID) != nil
        let invalidatedAuths = !(pendingAuthorizationsByThreadID.removeValue(forKey: threadID)?.isEmpty ?? true)
        let preservedDraft = draftsByThreadID[threadID] ?? ""
        let portableFacts = journal.portableRedactedFacts(policy: policy)

        return ProviderSwitchHandoff(
            fromProviderID: previousID,
            toProviderID: target.id,
            preservedDraftText: preservedDraft,
            portableFacts: portableFacts,
            discardedContinuationState: discardedContinuation,
            invalidatedPendingAuthorizations: invalidatedAuths,
            requiresAttachmentReconfirmation: true,
            notice: "Switched to \(target.displayName) (\(target.executionLocation.displayLabel)). Previous continuation state was cleared; reconfirm any attachments before sending."
        )
    }

    public func beginStreamingRequest(threadID: UUID, requestID: UUID = UUID()) -> UUID {
        if case .streaming(let priorID, _) = streamStateByThreadID[threadID] {
            obsoleteRequestIDs.insert(priorID)
        }
        streamStateByThreadID[threadID] = .streaming(requestID: requestID, partialText: "")
        return requestID
    }

    @discardableResult
    public func acceptStreamDelta(requestID: UUID, threadID: UUID, delta: String) -> Bool {
        guard !obsoleteRequestIDs.contains(requestID),
              case .streaming(let activeID, let currentText) = streamStateByThreadID[threadID],
              activeID == requestID else {
            return false
        }
        streamStateByThreadID[threadID] = .streaming(requestID: requestID, partialText: currentText + delta)
        return true
    }

    public func stopGeneration(threadID: UUID) {
        guard case .streaming(let activeID, let partial) = streamStateByThreadID[threadID] else {
            return
        }
        obsoleteRequestIDs.insert(activeID)
        streamStateByThreadID[threadID] = .cancelled(requestID: activeID, partialText: partial)
    }

    public func markConnectionDropped(
        requestID: UUID,
        threadID: UUID,
        reason: String,
        canContinue: Bool
    ) {
        guard !obsoleteRequestIDs.contains(requestID),
              case .streaming(let activeID, let partial) = streamStateByThreadID[threadID],
              activeID == requestID else {
            return
        }
        streamStateByThreadID[threadID] = .interrupted(
            requestID: activeID,
            partialText: partial,
            canRetry: true,
            canContinue: canContinue,
            reason: reason
        )
    }

    /// Marks stream completion ONLY if `requestID` is still active (never on EOF after Stop or drop).
    @discardableResult
    public func completeRequest(requestID: UUID, threadID: UUID) -> Bool {
        guard !obsoleteRequestIDs.contains(requestID),
              case .streaming(let activeID, let text) = streamStateByThreadID[threadID],
              activeID == requestID else {
            return false
        }
        streamStateByThreadID[threadID] = .completed(requestID: activeID, finalText: text)
        return true
    }

    public func streamState(forThread threadID: UUID) -> StreamLifecycleState {
        streamStateByThreadID[threadID] ?? .idle
    }

    private func offlineProvider() -> AssistantProviderDescriptor {
        providersByID["vela.offline.deterministic"]
            ?? AssistantProviderDescriptor.offlineDeterministicPreset()
    }
}
