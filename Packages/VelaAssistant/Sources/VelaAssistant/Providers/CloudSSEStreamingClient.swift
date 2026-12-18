import Foundation
import os
import VelaCore

public protocol CloudByteStreamTransport: Sendable {
    func streamBytes(for request: URLRequest) async throws -> (statusCode: Int, stream: AsyncThrowingStream<Data, Error>)
}

/// Concrete `URLSession` streaming transport that uses an ephemeral, cookie-free, cache-free
/// session and blocks every HTTP redirect so credentials are never forwarded across hosts or downgraded.
public final class URLSessionCloudByteStreamTransport: NSObject, CloudByteStreamTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private struct CancellationSlot: Sendable {
        var task: Task<Void, Never>?
        var isCancelled: Bool = false
    }

    private let session: URLSession
    private let ownsSession: Bool

    public init(session: URLSession?) {
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            config.urlCredentialStorage = nil
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: config)
            self.ownsSession = true
        }
        super.init()
    }

    public convenience override init() {
        self.init(session: nil)
    }

    deinit {
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if let originalURL = task.originalRequest?.url,
           let destinationURL = request.url,
           let approvedHost = originalURL.host {
            _ = ModelProviderRouter.validateRedirectForCredentials(
                from: originalURL,
                to: destinationURL,
                approvedHost: approvedHost
            )
        }
        // Refuse every HTTP redirect on authenticated cloud AI calls so credentials are never replayed or downgraded.
        completionHandler(nil)
    }

    public func streamBytes(
        for request: URLRequest
    ) async throws -> (statusCode: Int, stream: AsyncThrowingStream<Data, Error>) {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Data.self, throwing: Error.self)
        let cancellationSlot = OSAllocatedUnfairLock(initialState: CancellationSlot())
        let activeSession = self.session

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (headerContinuation: CheckedContinuation<(statusCode: Int, stream: AsyncThrowingStream<Data, Error>), Error>) in
                let readerTask = Task {
                    var didResumeHeader = false
                    do {
                        try Task.checkCancellation()
                        let (bytes, response) = try await activeSession.bytes(for: request, delegate: self)
                        guard let httpResponse = response as? HTTPURLResponse else {
                            didResumeHeader = true
                            headerContinuation.resume(throwing: CloudStreamingError.transportFailure("Non-HTTP response received."))
                            continuation.finish()
                            return
                        }
                        if (300...399).contains(httpResponse.statusCode) {
                            didResumeHeader = true
                            headerContinuation.resume(throwing: CloudStreamingError.redirectBlocked)
                            continuation.finish()
                            return
                        }
                        didResumeHeader = true
                        headerContinuation.resume(returning: (statusCode: httpResponse.statusCode, stream: stream))

                        var buffer: [UInt8] = []
                        buffer.reserveCapacity(1024)
                        for try await byte in bytes {
                            if Task.isCancelled {
                                continuation.finish(throwing: CloudStreamingError.cancelled)
                                return
                            }
                            buffer.append(byte)
                            if byte == 0x0A || buffer.count >= 1024 {
                                continuation.yield(Data(buffer))
                                buffer.removeAll(keepingCapacity: true)
                            }
                        }
                        if !buffer.isEmpty {
                            continuation.yield(Data(buffer))
                        }
                        continuation.finish()
                    } catch is CancellationError {
                        if !didResumeHeader { headerContinuation.resume(throwing: CloudStreamingError.cancelled) }
                        continuation.finish(throwing: CloudStreamingError.cancelled)
                    } catch {
                        let mapped: Error
                        if let urlError = error as? URLError, urlError.code == .cancelled {
                            mapped = CloudStreamingError.cancelled
                        } else if let streamingError = error as? CloudStreamingError {
                            mapped = streamingError
                        } else {
                            mapped = CloudStreamingError.transportFailure(RedactionGuard.redactString(error.localizedDescription))
                        }
                        if !didResumeHeader { headerContinuation.resume(throwing: mapped) }
                        continuation.finish(throwing: mapped)
                    }
                }
                let alreadyCancelled = cancellationSlot.withLock { state -> Bool in
                    state.task = readerTask
                    return state.isCancelled
                }
                if alreadyCancelled { readerTask.cancel() }
                continuation.onTermination = { _ in readerTask.cancel() }
            }
        } onCancel: {
            let taskToCancel = cancellationSlot.withLock { state -> Task<Void, Never>? in
                state.isCancelled = true
                return state.task
            }
            taskToCancel?.cancel()
        }
    }
}

public enum CloudStreamChunk: Sendable, Equatable {
    case textDelta(String)
    case statusNote(String)
    case usage(inputTokens: Int?, outputTokens: Int?)
    case completed
}

public enum CloudStreamingError: Error, Sendable, Equatable {
    case missingConsent
    case missingAPIKey(providerID: String)
    case unsupportedProtocol
    case invalidEndpoint(String)
    case redirectBlocked
    case httpError(statusCode: Int, message: String?)
    case cancelled
    case transportFailure(String)
}

public struct CloudStreamingRequest: Sendable {
    public let provider: AssistantProviderDescriptor
    public let redactedPreview: RedactedOutgoingPreview
    public let consent: CloudTransmissionConsent
    public let systemPrompt: String
    public let userPrompt: String
    public let reasoningEffort: ReasoningEffortOption?
    public let apiKey: String

    public init(
        provider: AssistantProviderDescriptor, redactedPreview: RedactedOutgoingPreview,
        consent: CloudTransmissionConsent, systemPrompt: String, userPrompt: String,
        reasoningEffort: ReasoningEffortOption? = nil, apiKey: String
    ) {
        self.provider = provider
        self.redactedPreview = redactedPreview
        self.consent = consent
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
        self.reasoningEffort = reasoningEffort
        self.apiKey = apiKey
    }
}

/// Consent-gated, HTTPS/SSRF-validated SSE streaming client for OpenAI, Anthropic, and Google Gemini.
public struct CloudSSEStreamingClient: Sendable {
    private let transport: any CloudByteStreamTransport

    public init(transport: any CloudByteStreamTransport = URLSessionCloudByteStreamTransport()) {
        self.transport = transport
    }

    public func buildURLRequest(for request: CloudStreamingRequest) throws -> URLRequest {
        guard request.provider.id == request.redactedPreview.providerID,
              request.consent.satisfies(request.redactedPreview) else {
            throw CloudStreamingError.missingConsent
        }

        let trimmedKey = request.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw CloudStreamingError.missingAPIKey(providerID: request.provider.id)
        }
        guard let wireProtocol = request.provider.wireProtocol else {
            throw CloudStreamingError.unsupportedProtocol
        }
        guard let endpointURL = request.provider.endpointURL else {
            throw CloudStreamingError.invalidEndpoint("Missing cloud endpoint URL.")
        }

        let validated: ValidatedEndpoint
        do {
            validated = try EndpointValidator.validateExternalHTTPS(endpointURL)
        } catch {
            throw CloudStreamingError.invalidEndpoint(error.localizedDescription)
        }

        guard case .optInCloud(let expectedHost) = request.provider.executionLocation,
              validated.host == expectedHost.lowercased() else {
            throw CloudStreamingError.invalidEndpoint("Endpoint host '\(validated.host)' does not match provider configuration.")
        }
        guard validated.host == request.consent.approvedHost.lowercased() else {
            throw CloudStreamingError.missingConsent
        }

        let modelID = request.provider.modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelID.isEmpty else {
            throw CloudStreamingError.invalidEndpoint("Missing model identifier for provider '\(request.provider.id)'.")
        }

        if wireProtocol == .googleGemini,
           let items = URLComponents(url: validated.url, resolvingAgainstBaseURL: false)?.queryItems,
           items.contains(where: { $0.name.lowercased() == "key" || $0.value?.contains(trimmedKey) == true }) {
            throw CloudStreamingError.invalidEndpoint("Gemini API keys must be passed via x-goog-api-key header, never in URL query parameters.")
        }

        var urlRequest = URLRequest(url: validated.url)
        urlRequest.httpMethod = "POST"
        urlRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        urlRequest.httpShouldHandleCookies = false
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let effortWire = request.reasoningEffort?.wireValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeEffort = (effortWire?.isEmpty == false) ? effortWire : nil

        switch wireProtocol {
        case .openAIResponses:
            urlRequest.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            urlRequest.httpBody = try CloudWireCodec.encodeOpenAI(
                model: modelID, systemPrompt: request.systemPrompt, userPrompt: request.userPrompt, effort: activeEffort
            )
        case .anthropicMessages:
            urlRequest.setValue(trimmedKey, forHTTPHeaderField: "x-api-key")
            urlRequest.setValue(request.provider.apiVersion ?? "2023-06-01", forHTTPHeaderField: "anthropic-version")
            urlRequest.httpBody = try CloudWireCodec.encodeAnthropic(
                model: modelID, systemPrompt: request.systemPrompt, userPrompt: request.userPrompt, effort: activeEffort
            )
        case .googleGemini:
            urlRequest.setValue(trimmedKey, forHTTPHeaderField: "x-goog-api-key")
            urlRequest.httpBody = try CloudWireCodec.encodeGemini(
                systemPrompt: request.systemPrompt, userPrompt: request.userPrompt, effort: activeEffort
            )
        }
        return urlRequest
    }

    public func stream(_ request: CloudStreamingRequest) -> AsyncThrowingStream<CloudStreamChunk, Error> {
        let transport = self.transport
        return AsyncThrowingStream { continuation in
            let task = Task {
                let redactionPolicy = RedactionPolicy(
                    customSecretTokens: [request.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }
                )
                do {
                    try Task.checkCancellation()
                    let urlRequest = try buildURLRequest(for: request)
                    guard let wireProtocol = request.provider.wireProtocol else {
                        throw CloudStreamingError.unsupportedProtocol
                    }
                    let (statusCode, byteStream) = try await transport.streamBytes(for: urlRequest)
                    try Task.checkCancellation()
                    guard (200...299).contains(statusCode) else {
                        let message = await readErrorBodySnippet(from: byteStream, policy: redactionPolicy)
                        throw CloudStreamingError.httpError(statusCode: statusCode, message: message)
                    }

                    var parser = SSELineParser()
                    var decodeState = CloudWireCodec.DecodeState()
                    for try await chunk in byteStream {
                        if Task.isCancelled { throw CloudStreamingError.cancelled }
                        for event in parser.append(chunk) {
                            let chunks = try CloudWireCodec.decode(
                                event: event, protocol: wireProtocol, state: &decodeState, policy: redactionPolicy
                            )
                            for item in chunks { continuation.yield(item) }
                        }
                    }
                    if Task.isCancelled { throw CloudStreamingError.cancelled }
                    for event in parser.finish() {
                        let chunks = try CloudWireCodec.decode(
                            event: event, protocol: wireProtocol, state: &decodeState, policy: redactionPolicy
                        )
                        for item in chunks { continuation.yield(item) }
                    }
                    if wireProtocol == .googleGemini && !decodeState.didEmitCompleted {
                        decodeState.didEmitCompleted = true
                        continuation.yield(.completed)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CloudStreamingError.cancelled)
                } catch let error as CloudStreamingError {
                    continuation.finish(throwing: error)
                } catch {
                    let message = RedactionGuard.redactString(error.localizedDescription, policy: redactionPolicy)
                    continuation.finish(throwing: CloudStreamingError.transportFailure(message))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func readErrorBodySnippet(from stream: AsyncThrowingStream<Data, Error>, policy: RedactionPolicy) async -> String? {
        var collected = Data()
        do {
            for try await chunk in stream {
                collected.append(chunk.prefix(max(0, 4096 - collected.count)))
                if collected.count >= 4096 { break }
            }
        } catch {}
        guard !collected.isEmpty else { return nil }
        let raw = String(decoding: collected, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        return String(RedactionGuard.redactString(raw, policy: policy).prefix(512))
    }
}
