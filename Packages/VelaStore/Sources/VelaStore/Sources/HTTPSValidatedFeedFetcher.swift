import Foundation
import os
import VelaCore

/// Result of a validated HTTPS feed fetch including raw payload, final URL, status, and optional ETag.
public struct ValidatedFeedFetchResponse: Sendable, Hashable {
    public let data: Data
    public let finalURL: URL
    public let statusCode: Int
    public let eTag: String?

    public init(data: Data, finalURL: URL, statusCode: Int, eTag: String? = nil) {
        self.data = data
        self.finalURL = finalURL
        self.statusCode = statusCode
        self.eTag = eTag
    }
}

/// Default `StoreHTTPDataTransport` backed by a dedicated ephemeral `URLSession` enforcing
/// P5 redirect safety (`EndpointValidator.evaluateRedirect`), cross-origin credential stripping,
/// and streaming response byte-cap protection.
public final class URLSessionStoreHTTPDataTransport: StoreHTTPDataTransport, @unchecked Sendable {
    public static let defaultMaxResponseBytes = 20 * 1024 * 1024

    private let session: URLSession
    private let delegate: RedirectValidatingDataDelegate

    public static func defaultSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return config
    }

    public init(
        configuration: URLSessionConfiguration = URLSessionStoreHTTPDataTransport.defaultSessionConfiguration(),
        maxResponseBytes: Int = URLSessionStoreHTTPDataTransport.defaultMaxResponseBytes,
        approvedHosts: Set<String>? = nil
    ) {
        let copied = (configuration.copy() as? URLSessionConfiguration) ?? configuration
        let delegate = RedirectValidatingDataDelegate(
            maxResponseBytes: max(1024, maxResponseBytes),
            approvedHosts: approvedHosts
        )
        self.delegate = delegate
        self.session = URLSession(configuration: copied, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else {
            throw VelaError.networkBlocked(
                stage: "https_fetch",
                summary: "Request is missing a valid URL.",
                code: "HTTP_MISSING_URL"
            )
        }
        _ = try EndpointValidator.validateExternalHTTPS(url)

        let task = session.dataTask(with: request)
        let taskID = task.taskIdentifier
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    task.cancel()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                delegate.register(taskID: taskID, continuation: continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Production `SourceFeedFetcher` backed by a dedicated HTTPS-only `URLSession` with per-hop
/// `EndpointValidator.evaluateRedirect` enforcement and a 20 MB streaming response cap.
public final class HTTPSValidatedFeedFetcher: SourceFeedFetcher, @unchecked Sendable {
    public static let maxFeedResponseBytes = 20 * 1024 * 1024

    private let transport: URLSessionStoreHTTPDataTransport

    public init(
        configuration: URLSessionConfiguration = URLSessionStoreHTTPDataTransport.defaultSessionConfiguration(),
        maxResponseBytes: Int = HTTPSValidatedFeedFetcher.maxFeedResponseBytes,
        approvedHosts: Set<String>? = nil
    ) {
        self.transport = URLSessionStoreHTTPDataTransport(
            configuration: configuration,
            maxResponseBytes: maxResponseBytes,
            approvedHosts: approvedHosts
        )
    }

    public func fetchFeedData(from url: URL) async throws -> Data {
        let response = try await fetchFeedResponse(from: url)
        guard (200...299).contains(response.statusCode) else {
            throw VelaError.networkBlocked(
                stage: "source_fetch",
                summary: "Source feed returned HTTP \(response.statusCode).",
                code: "SOURCE_HTTP_\(response.statusCode)"
            )
        }
        return response.data
    }

    public func fetchFeedResponse(
        from url: URL,
        ifNoneMatch: String? = nil
    ) async throws -> ValidatedFeedFetchResponse {
        let validated = try EndpointValidator.validateExternalHTTPS(url)
        var request = URLRequest(url: validated.url)
        request.httpMethod = "GET"
        request.setValue("application/json, */*;q=0.8", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        if let eTag = ifNoneMatch?.trimmingCharacters(in: .whitespacesAndNewlines), !eTag.isEmpty {
            request.setValue(eTag, forHTTPHeaderField: "If-None-Match")
        }

        let (data, httpResponse) = try await transport.data(for: request)
        let finalCandidate = httpResponse.url ?? validated.url
        let validatedFinal = try EndpointValidator.validateExternalHTTPS(finalCandidate)
        let responseETag = httpResponse.value(forHTTPHeaderField: "ETag")

        if httpResponse.statusCode == 304 && ifNoneMatch != nil {
            return ValidatedFeedFetchResponse(
                data: Data(),
                finalURL: validatedFinal.url,
                statusCode: 304,
                eTag: responseETag ?? ifNoneMatch
            )
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw VelaError.networkBlocked(
                stage: "source_fetch",
                summary: "Source feed returned HTTP \(httpResponse.statusCode).",
                code: "SOURCE_HTTP_\(httpResponse.statusCode)"
            )
        }

        return ValidatedFeedFetchResponse(
            data: data,
            finalURL: validatedFinal.url,
            statusCode: httpResponse.statusCode,
            eTag: responseETag
        )
    }
}

private struct ValidatedHTTPTaskState: Sendable {
    var response: HTTPURLResponse?
    var buffer = Data()
    var failureError: VelaError?
    let continuation: CheckedContinuation<(Data, HTTPURLResponse), any Error>
}

private final class RedirectValidatingDataDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxResponseBytes: Int
    private let approvedHosts: Set<String>?
    private let stateLock = OSAllocatedUnfairLock(initialState: [Int: ValidatedHTTPTaskState]())

    init(maxResponseBytes: Int, approvedHosts: Set<String>?) {
        self.maxResponseBytes = maxResponseBytes
        self.approvedHosts = approvedHosts
        super.init()
    }

    func register(
        taskID: Int,
        continuation: CheckedContinuation<(Data, HTTPURLResponse), any Error>
    ) {
        stateLock.withLock { tasks in
            tasks[taskID] = ValidatedHTTPTaskState(continuation: continuation)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let previousURL = response.url ?? task.currentRequest?.url ?? task.originalRequest?.url,
              let destinationURL = request.url else {
            recordFailure(
                taskID: task.taskIdentifier,
                error: VelaError.networkBlocked(
                    stage: "https_redirect",
                    summary: "Redirect was missing a valid origin or destination URL.",
                    code: "REDIRECT_BLOCKED"
                )
            )
            completionHandler(nil)
            task.cancel()
            return
        }

        let decision = EndpointValidator.evaluateRedirect(
            from: previousURL,
            to: destinationURL,
            approvedHosts: approvedHosts
        )
        guard decision.allowed else {
            recordFailure(
                taskID: task.taskIdentifier,
                error: VelaError.networkBlocked(
                    stage: "https_redirect",
                    summary: decision.reason ?? "Redirect destination failed HTTPS safety validation.",
                    code: "REDIRECT_BLOCKED"
                )
            )
            completionHandler(nil)
            task.cancel()
            return
        }

        var sanitized = request
        if decision.stripCredentials {
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
            sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
            sanitized.httpShouldHandleCookies = false
        }
        completionHandler(sanitized)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let httpResponse = response as? HTTPURLResponse else {
            recordFailure(
                taskID: dataTask.taskIdentifier,
                error: VelaError.networkBlocked(
                    stage: "https_fetch",
                    summary: "Server returned a non-HTTP response.",
                    code: "HTTP_INVALID_RESPONSE"
                )
            )
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(maxResponseBytes) {
            recordFailure(
                taskID: dataTask.taskIdentifier,
                error: VelaError.networkBlocked(
                    stage: "https_fetch",
                    summary: "Response exceeded the maximum permitted size (\(maxResponseBytes) bytes).",
                    code: "HTTP_RESPONSE_TOO_LARGE"
                )
            )
            completionHandler(.cancel)
            return
        }
        stateLock.withLock { $0[dataTask.taskIdentifier]?.response = httpResponse }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let exceeded = stateLock.withLock { tasks -> Bool in
            guard var entry = tasks[dataTask.taskIdentifier] else { return false }
            if entry.buffer.count + data.count > maxResponseBytes {
                entry.failureError = VelaError.networkBlocked(
                    stage: "https_fetch",
                    summary: "Response exceeded the maximum permitted size (\(maxResponseBytes) bytes).",
                    code: "HTTP_RESPONSE_TOO_LARGE"
                )
                tasks[dataTask.taskIdentifier] = entry
                return true
            }
            entry.buffer.append(data)
            tasks[dataTask.taskIdentifier] = entry
            return false
        }
        if exceeded {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let entry = stateLock.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else {
            return
        }
        if let failureError = entry.failureError {
            entry.continuation.resume(throwing: failureError)
            return
        }
        if let error {
            if let urlError = error as? URLError, urlError.code == .cancelled {
                entry.continuation.resume(throwing: CancellationError())
            } else {
                entry.continuation.resume(throwing: error)
            }
            return
        }
        guard let httpResponse = entry.response else {
            entry.continuation.resume(
                throwing: VelaError.networkBlocked(
                    stage: "https_fetch",
                    summary: "Server finished without returning an HTTP response.",
                    code: "HTTP_MISSING_RESPONSE"
                )
            )
            return
        }
        if let finalURL = httpResponse.url {
            do {
                _ = try EndpointValidator.validateExternalHTTPS(finalURL)
            } catch {
                entry.continuation.resume(throwing: error)
                return
            }
        }
        entry.continuation.resume(returning: (entry.buffer, httpResponse))
    }

    private func recordFailure(taskID: Int, error: VelaError) {
        stateLock.withLock { tasks in
            if tasks[taskID]?.failureError == nil {
                tasks[taskID]?.failureError = error
            }
        }
    }
}
