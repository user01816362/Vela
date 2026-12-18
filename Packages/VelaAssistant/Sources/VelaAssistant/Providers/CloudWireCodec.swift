import Foundation

/// Internal wire payload encoder and SSE JSON event decoder for OpenAI Responses,
/// Anthropic Messages, and Google Gemini SSE streams.
enum CloudWireCodec: Sendable {
    struct DecodeState: Sendable {
        var didEmitCompleted = false
        var anthropicInputTokens: Int?
    }

    private struct OpenAIRequest: Encodable {
        struct Reasoning: Encodable { let effort: String }
        let model: String
        let stream: Bool
        let instructions: String
        let input: String
        let reasoning: Reasoning?
    }

    private struct AnthropicRequest: Encodable {
        struct Message: Encodable { let role: String; let content: String }
        struct Thinking: Encodable { let type: String }
        struct OutputConfig: Encodable { let effort: String }
        let model: String
        let max_tokens: Int
        let stream: Bool
        let system: String
        let messages: [Message]
        let thinking: Thinking?
        let output_config: OutputConfig?
    }

    private struct GeminiRequest: Encodable {
        struct Part: Encodable { let text: String }
        struct SystemInstruction: Encodable { let parts: [Part] }
        struct Content: Encodable { let role: String; let parts: [Part] }
        struct ThinkingConfig: Encodable { let thinkingLevel: String }
        struct GenerationConfig: Encodable { let thinkingConfig: ThinkingConfig }
        let system_instruction: SystemInstruction
        let contents: [Content]
        let generationConfig: GenerationConfig?
    }

    private struct OpenAIEventPayload: Decodable {
        struct Usage: Decodable { let input_tokens: Int?; let output_tokens: Int? }
        struct ResponseObject: Decodable { let usage: Usage? }
        struct ErrorObject: Decodable { let message: String? }
        let type: String?
        let delta: String?
        let usage: Usage?
        let response: ResponseObject?
        let error: ErrorObject?
    }

    private struct AnthropicEventPayload: Decodable {
        struct Delta: Decodable { let type: String?; let text: String? }
        struct Usage: Decodable { let input_tokens: Int?; let output_tokens: Int? }
        struct MessageObject: Decodable { let usage: Usage? }
        struct ErrorObject: Decodable { let message: String? }
        let type: String?
        let delta: Delta?
        let message: MessageObject?
        let usage: Usage?
        let error: ErrorObject?
    }

    private struct GeminiEventPayload: Decodable {
        struct Part: Decodable { let text: String?; let thought: Bool? }
        struct Content: Decodable { let parts: [Part]? }
        struct Candidate: Decodable { let content: Content? }
        struct UsageMetadata: Decodable { let promptTokenCount: Int?; let candidatesTokenCount: Int? }
        struct ErrorObject: Decodable { let message: String? }
        let candidates: [Candidate]?
        let usageMetadata: UsageMetadata?
        let error: ErrorObject?
    }

    static func encodeOpenAI(
        model: String,
        systemPrompt: String,
        userPrompt: String,
        effort: String?
    ) throws -> Data {
        let body = OpenAIRequest(
            model: model,
            stream: true,
            instructions: systemPrompt,
            input: userPrompt,
            reasoning: effort.map { OpenAIRequest.Reasoning(effort: $0.lowercased()) }
        )
        return try encodeJSON(body)
    }

    static func encodeAnthropic(
        model: String,
        systemPrompt: String,
        userPrompt: String,
        effort: String?
    ) throws -> Data {
        let body = AnthropicRequest(
            model: model,
            max_tokens: 2048,
            stream: true,
            system: systemPrompt,
            messages: [.init(role: "user", content: userPrompt)],
            thinking: effort != nil ? .init(type: "adaptive") : nil,
            output_config: effort.map { .init(effort: $0.lowercased()) }
        )
        return try encodeJSON(body)
    }

    static func encodeGemini(
        systemPrompt: String,
        userPrompt: String,
        effort: String?
    ) throws -> Data {
        let level: String? = effort.map { raw in
            let upper = raw.uppercased()
            return (upper == "LOW" || upper == "MEDIUM" || upper == "HIGH") ? upper : "HIGH"
        }
        let body = GeminiRequest(
            system_instruction: .init(parts: [.init(text: systemPrompt)]),
            contents: [.init(role: "user", parts: [.init(text: userPrompt)])],
            generationConfig: level.map { .init(thinkingConfig: .init(thinkingLevel: $0)) }
        )
        return try encodeJSON(body)
    }

    static func decode(
        event: SSEEvent,
        protocol wireProtocol: CloudWireProtocol,
        state: inout DecodeState,
        policy: RedactionPolicy
    ) throws -> [CloudStreamChunk] {
        let trimmedData = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedData.isEmpty, trimmedData != "[DONE]" else { return [] }
        let payloadData = Data(trimmedData.utf8)

        switch wireProtocol {
        case .openAIResponses:
            return try decodeOpenAI(event: event, data: payloadData, state: &state, policy: policy)
        case .anthropicMessages:
            return try decodeAnthropic(event: event, data: payloadData, state: &state, policy: policy)
        case .googleGemini:
            return try decodeGemini(data: payloadData, policy: policy)
        }
    }

    private static func encodeJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    private static func decodeOpenAI(
        event: SSEEvent,
        data: Data,
        state: inout DecodeState,
        policy: RedactionPolicy
    ) throws -> [CloudStreamChunk] {
        let payload = try? JSONDecoder().decode(OpenAIEventPayload.self, from: data)
        let eventType = payload?.type ?? event.event
        switch eventType {
        case "response.output_text.delta":
            if let delta = payload?.delta, !delta.isEmpty {
                return [.textDelta(delta)]
            }
        case "response.reasoning_summary_text.delta", "response.reasoning.delta":
            return [.statusNote("Reasoning…")]
        case "response.completed":
            var chunks: [CloudStreamChunk] = []
            if let usage = payload?.response?.usage ?? payload?.usage,
               usage.input_tokens != nil || usage.output_tokens != nil {
                chunks.append(.usage(inputTokens: usage.input_tokens, outputTokens: usage.output_tokens))
            }
            if !state.didEmitCompleted {
                state.didEmitCompleted = true
                chunks.append(.completed)
            }
            return chunks
        case "error", "response.failed":
            let message = payload?.error?.message ?? "Cloud stream failed."
            throw CloudStreamingError.transportFailure(RedactionGuard.redactString(message, policy: policy))
        default:
            break
        }
        return []
    }

    private static func decodeAnthropic(
        event: SSEEvent,
        data: Data,
        state: inout DecodeState,
        policy: RedactionPolicy
    ) throws -> [CloudStreamChunk] {
        let payload = try? JSONDecoder().decode(AnthropicEventPayload.self, from: data)
        let eventType = payload?.type ?? event.event
        switch eventType {
        case "message_start":
            if let input = payload?.message?.usage?.input_tokens {
                state.anthropicInputTokens = input
            }
        case "content_block_delta":
            if payload?.delta?.type == "text_delta", let text = payload?.delta?.text, !text.isEmpty {
                return [.textDelta(text)]
            }
            if payload?.delta?.type == "thinking_delta" {
                return [.statusNote("Reasoning…")]
            }
        case "message_delta":
            if let usage = payload?.usage {
                let input = usage.input_tokens ?? state.anthropicInputTokens
                if input != nil || usage.output_tokens != nil {
                    return [.usage(inputTokens: input, outputTokens: usage.output_tokens)]
                }
            }
        case "message_stop":
            if !state.didEmitCompleted {
                state.didEmitCompleted = true
                return [.completed]
            }
        case "error":
            let message = payload?.error?.message ?? "Cloud stream failed."
            throw CloudStreamingError.transportFailure(RedactionGuard.redactString(message, policy: policy))
        default:
            break
        }
        return []
    }

    private static func decodeGemini(
        data: Data,
        policy: RedactionPolicy
    ) throws -> [CloudStreamChunk] {
        guard let payload = try? JSONDecoder().decode(GeminiEventPayload.self, from: data) else {
            return []
        }
        if let errorMessage = payload.error?.message {
            throw CloudStreamingError.transportFailure(RedactionGuard.redactString(errorMessage, policy: policy))
        }
        var chunks: [CloudStreamChunk] = []
        for part in payload.candidates?.first?.content?.parts ?? [] {
            if part.thought == true {
                chunks.append(.statusNote("Reasoning…"))
            } else if let text = part.text, !text.isEmpty {
                chunks.append(.textDelta(text))
            }
        }
        if let usage = payload.usageMetadata,
           usage.promptTokenCount != nil || usage.candidatesTokenCount != nil {
            chunks.append(.usage(inputTokens: usage.promptTokenCount, outputTokens: usage.candidatesTokenCount))
        }
        return chunks
    }
}
