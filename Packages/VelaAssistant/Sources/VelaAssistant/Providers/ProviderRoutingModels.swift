import Foundation
import VelaCore

public enum ProviderRoutingError: Error, Sendable, Equatable {
    case providerNotRegistered(String)
    case accountScopeMismatch(expected: String?, actual: String?)
    case invalidCloudEndpoint(String)
    case credentialHostMismatch(expectedHost: String, attemptedHost: String)
    case explicitApprovalRequiredAfterPartialOutput
}

public struct ProviderSwitchHandoff: Sendable, Codable, Hashable {
    public let fromProviderID: String
    public let toProviderID: String
    public let preservedDraftText: String
    public let portableFacts: [VerifiedFact]
    public let discardedContinuationState: Bool
    public let invalidatedPendingAuthorizations: Bool
    public let requiresAttachmentReconfirmation: Bool
    public let notice: String

    public init(
        fromProviderID: String,
        toProviderID: String,
        preservedDraftText: String,
        portableFacts: [VerifiedFact],
        discardedContinuationState: Bool,
        invalidatedPendingAuthorizations: Bool,
        requiresAttachmentReconfirmation: Bool,
        notice: String
    ) {
        self.fromProviderID = fromProviderID
        self.toProviderID = toProviderID
        self.preservedDraftText = preservedDraftText
        self.portableFacts = portableFacts
        self.discardedContinuationState = discardedContinuationState
        self.invalidatedPendingAuthorizations = invalidatedPendingAuthorizations
        self.requiresAttachmentReconfirmation = requiresAttachmentReconfirmation
        self.notice = notice
    }
}

public enum StreamLifecycleState: Sendable, Codable, Hashable {
    case idle
    case streaming(requestID: UUID, partialText: String)
    case completed(requestID: UUID, finalText: String)
    case interrupted(requestID: UUID, partialText: String, canRetry: Bool, canContinue: Bool, reason: String)
    case cancelled(requestID: UUID, partialText: String)

    public var hasPartialOutput: Bool {
        switch self {
        case .streaming(_, let text), .interrupted(_, let text, _, _, _), .cancelled(_, let text):
            return !text.isEmpty
        case .idle, .completed:
            return false
        }
    }
}

public enum ProviderRouteDecision: Sendable, Equatable {
    case offlineDeterministic(provider: AssistantProviderDescriptor, notice: String?)
    case readyLocalOnDevice(provider: AssistantProviderDescriptor, effort: EffortResolution)
    case readyOptInCloud(
        provider: AssistantProviderDescriptor,
        validatedEndpoint: ValidatedEndpoint,
        effort: EffortResolution,
        consent: CloudTransmissionConsent
    )
    case requiresCloudConsent(provider: AssistantProviderDescriptor, preview: RedactedOutgoingPreview)
    case blocked(reason: String, fallbackProvider: AssistantProviderDescriptor, nextStep: String)
}
