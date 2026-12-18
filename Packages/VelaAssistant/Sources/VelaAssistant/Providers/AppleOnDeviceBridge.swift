import Foundation
import VelaCore

#if os(iOS) && canImport(FoundationModels)
import FoundationModels
#endif

public enum AppleOnDeviceAvailability: Sendable, Codable, Hashable {
    case available(contextWindowTokens: Int)
    case unavailableDeviceNotEligible
    case unavailableAppleIntelligenceDisabled
    case unavailableModelNotReady
    case unavailableUnsupportedLocale(identifier: String)
    case unavailablePlatform

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    public var userFacingStatus: String {
        switch self {
        case .available:
            return "Apple on-device model is ready."
        case .unavailableDeviceNotEligible:
            return "This device does not support Apple Intelligence on-device models."
        case .unavailableAppleIntelligenceDisabled:
            return "Apple Intelligence is turned off in Settings."
        case .unavailableModelNotReady:
            return "The on-device model is still preparing or downloading."
        case .unavailableUnsupportedLocale(let identifier):
            return "The on-device model does not currently support locale '\(identifier)'."
        case .unavailablePlatform:
            return "Apple on-device FoundationModels is unavailable in this environment."
        }
    }

    public var nextStepGuidance: String {
        switch self {
        case .available:
            return "Continue on this device."
        case .unavailableDeviceNotEligible:
            return "Continue with Offline Diagnostics, or opt in explicitly to a cloud provider."
        case .unavailableAppleIntelligenceDisabled:
            return "Enable Apple Intelligence in Settings or continue with Offline Diagnostics."
        case .unavailableModelNotReady:
            return "Wait for model preparation to complete or use Offline Diagnostics now."
        case .unavailableUnsupportedLocale:
            return "Continue with Offline Diagnostics or choose a supported language."
        case .unavailablePlatform:
            return "Use Offline Diagnostics."
        }
    }
}

public protocol AppleOnDeviceAvailabilityProviding: Sendable {
    func checkAvailability(locale: Locale) -> AppleOnDeviceAvailability
}

/// Checks Apple's native iOS 27 `FoundationModels.SystemLanguageModel.default.availability`
/// and locale support with no legacy availability branches.
public struct SystemAppleOnDeviceAvailabilityProvider: AppleOnDeviceAvailabilityProviding {
    public init() {}

    public func checkAvailability(locale: Locale = .current) -> AppleOnDeviceAvailability {
        #if os(iOS) && canImport(FoundationModels)
        let model = SystemLanguageModel.default
        // `SystemLanguageModel.Availability` is `@frozen` with `.available` and `.unavailable(...)`.
        switch model.availability {
        case .available:
            guard model.supportsLocale(locale) else {
                return .unavailableUnsupportedLocale(identifier: locale.identifier)
            }
            return .available(contextWindowTokens: model.contextSize)
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .unavailableDeviceNotEligible
            case .appleIntelligenceNotEnabled:
                return .unavailableAppleIntelligenceDisabled
            case .modelNotReady:
                return .unavailableModelNotReady
            @unknown default:
                return .unavailableModelNotReady
            }
        }
        #else
        return .unavailablePlatform
        #endif
    }
}

/// Thin native `LanguageModelSession` streaming wrapper on iOS 27+.
/// Sends no tool definitions to the on-device model per `Research/Chat.md`.
public struct AppleOnDeviceSessionRunner: Sendable {
    public init() {}

    public func streamResponse(
        instructions: String,
        prompt: String
    ) -> AsyncThrowingStream<String, Error> {
        #if os(iOS) && canImport(FoundationModels)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let model = SystemLanguageModel.default
                    guard case .available = model.availability else {
                        continuation.finish(throwing: VelaError(
                            category: .unknown,
                            stage: "apple_on_device_stream",
                            userSummary: "Apple on-device model is currently unavailable.",
                            correctiveAction: "Use Offline Diagnostics or retry once the model is ready.",
                            technicalCode: "ON_DEVICE_MODEL_UNAVAILABLE",
                            isRetryable: true
                        ))
                        return
                    }
                    let session = LanguageModelSession(
                        model: model,
                        tools: [],
                        instructions: Instructions(instructions)
                    )
                    let stream = session.streamResponse(
                        to: Prompt(prompt),
                        options: GenerationOptions(),
                        contextOptions: ContextOptions()
                    )
                    var emittedPrefixCount = 0
                    for try await snapshot in stream {
                        if Task.isCancelled { break }
                        let full = snapshot.content
                        if full.count > emittedPrefixCount {
                            let start = full.index(full.startIndex, offsetBy: emittedPrefixCount)
                            let delta = String(full[start...])
                            emittedPrefixCount = full.count
                            if !delta.isEmpty {
                                continuation.yield(delta)
                            }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
        #else
        return AsyncThrowingStream { continuation in
            continuation.finish(throwing: VelaError(
                category: .unknown,
                stage: "apple_on_device_stream",
                userSummary: "Apple on-device FoundationModels is unavailable on this platform.",
                correctiveAction: "Continue with Offline Diagnostics.",
                technicalCode: "ON_DEVICE_PLATFORM_UNSUPPORTED",
                isRetryable: false
            ))
        }
        #endif
    }
}
