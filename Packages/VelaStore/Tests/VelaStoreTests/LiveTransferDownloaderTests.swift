import CryptoKit
import Foundation
import os
import Testing
import VelaCore
@testable import VelaStore

private enum MockRouteResponse: Sendable {
    case chunks(statusCode: Int, headers: [String: String], chunks: [Data])
    case stallAfterFirstChunk(
        statusCode: Int,
        headers: [String: String],
        firstChunk: Data,
        onChunkDelivered: @Sendable () -> Void
    )
    case redirect(location: URL, statusCode: Int)
}

private final class MockDownloadURLProtocol: URLProtocol, @unchecked Sendable {
    private static let stateLock = OSAllocatedUnfairLock(initialState: State())

    private struct State: Sendable {
        var routesByHost: [String: MockRouteResponse] = [:]
        var visitedURLs: [URL] = []
        var capturedHeadersByHost: [String: [String: String]] = [:]
    }

    static func register(host: String, route: MockRouteResponse) {
        stateLock.withLock { $0.routesByHost[host.lowercased()] = route }
    }

    static func clear(host: String) {
        stateLock.withLock { state in
            let key = host.lowercased()
            state.routesByHost.removeValue(forKey: key)
            state.capturedHeadersByHost.removeValue(forKey: key)
        }
    }

    static func resetVisited() {
        stateLock.withLock { $0.visitedURLs.removeAll() }
    }

    static func visitedURLs() -> [URL] {
        stateLock.withLock { $0.visitedURLs }
    }

    static func capturedHeaders(forHost host: String) -> [String: String] {
        stateLock.withLock { $0.capturedHeadersByHost[host.lowercased()] ?? [:] }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let host = url.host?.lowercased() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let headers = request.allHTTPHeaderFields ?? [:]
        let route = Self.stateLock.withLock { state -> MockRouteResponse? in
            state.visitedURLs.append(url)
            state.capturedHeadersByHost[host] = headers
            return state.routesByHost[host]
        }

        guard let route else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }

        switch route {
        case .chunks(let statusCode, let responseHeaders, let chunks):
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: responseHeaders.isEmpty ? nil : responseHeaders
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)

        case .stallAfterFirstChunk(let statusCode, let responseHeaders, let firstChunk, let onChunkDelivered):
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: responseHeaders.isEmpty ? nil : responseHeaders
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: firstChunk)
            onChunkDelivered()
            // Intentionally keep the task open until pause/cancel triggers stopLoading().

        case .redirect(let location, let statusCode):
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": location.absoluteString]
            )!
            var redirectedRequest = request
            redirectedRequest.url = location
            client?.urlProtocol(self, wasRedirectedTo: redirectedRequest, redirectResponse: response)
        }
    }

    override func stopLoading() {}
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [TransferRecord]())

    func append(_ record: TransferRecord) {
        lock.withLock { $0.append(record) }
    }

    func snapshot() -> [TransferRecord] {
        lock.withLock { $0 }
    }
}

private final class AsyncSignal: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: State())

    private struct State: Sendable {
        var signaled = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    func signal() {
        let toResume = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.signaled = true
            let list = state.waiters
            state.waiters.removeAll()
            return list
        }
        for cont in toResume {
            cont.resume()
        }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let alreadySignaled = lock.withLock { state -> Bool in
                if state.signaled { return true }
                state.waiters.append(continuation)
                return false
            }
            if alreadySignaled {
                continuation.resume()
            }
        }
    }
}

@Suite("LiveTransferDownloader & HTTPSValidatedFeedFetcher", .serialized)
struct LiveTransferDownloaderTests {
    private func makeTestConfiguration() -> URLSessionConfiguration {
        let config = LiveTransferDownloader.defaultSessionConfiguration()
        config.protocolClasses = [MockDownloadURLProtocol.self]
        return config
    }

    private func makeTempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vela-live-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test("Streaming download verifies SHA-256, commits artifact on disk, and removes staging directory")
    func streamingDownloadAndSHA256Commit() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let host = "ok-\(UUID().uuidString.prefix(8)).example.com"
        defer { MockDownloadURLProtocol.clear(host: host) }

        let payload = Data(repeating: 0x5A, count: 16_384)
        let expectedDigest = sha256Hex(payload)
        let firstHalf = Data(payload.prefix(8_192))
        let secondHalf = Data(payload.dropFirst(8_192))
        MockDownloadURLProtocol.register(
            host: host,
            route: .chunks(
                statusCode: 200,
                headers: ["Content-Length": "\(payload.count)"],
                chunks: [firstHalf, secondHalf]
            )
        )

        let queue = TransferQueueEngine(rootDirectory: root)
        let downloader = LiveTransferDownloader(transferQueue: queue, configuration: makeTestConfiguration())
        defer { Task { await downloader.invalidate() } }

        let remoteURL = URL(string: "https://\(host)/Sample.ipa")!
        let enqueued = try await queue.enqueueTransfer(
            bundleIdentifier: "com.example.sample",
            appName: "Sample",
            outcome: .installOnDevice,
            sourceURL: remoteURL,
            suggestedFilename: "Sample.ipa",
            expectedTotalBytes: Int64(payload.count),
            expectedSHA256: expectedDigest
        )

        let progressRecorder = ProgressRecorder()
        let completed = try await downloader.startDownload(
            transferID: enqueued.id,
            remoteURL: remoteURL,
            expectedSHA256: expectedDigest
        ) { updated in
            progressRecorder.append(updated)
        }

        #expect(completed.job.stage == .completed)
        #expect(completed.job.artifactDigest == expectedDigest)
        let artifactID = try #require(completed.committedArtifactID)
        let committedBytes = try await queue.readCommittedArtifactData(id: artifactID)
        #expect(committedBytes == payload)

        let stagingURL = root.appendingPathComponent(enqueued.stagingDirectoryRelativePath)
        #expect(!FileManager.default.fileExists(atPath: stagingURL.path))
        #expect(!progressRecorder.snapshot().isEmpty)
    }

    @Test("SHA-256 mismatch fails closed, marks transfer failed, and deletes staging payload")
    func sha256MismatchFailsClosedAndDeletesStaging() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let host = "badhash-\(UUID().uuidString.prefix(8)).example.com"
        defer { MockDownloadURLProtocol.clear(host: host) }

        let payload = Data("corrupted-or-tampered-payload".utf8)
        MockDownloadURLProtocol.register(
            host: host,
            route: .chunks(
                statusCode: 200,
                headers: ["Content-Length": "\(payload.count)"],
                chunks: [payload]
            )
        )

        let queue = TransferQueueEngine(rootDirectory: root)
        let downloader = LiveTransferDownloader(transferQueue: queue, configuration: makeTestConfiguration())
        defer { Task { await downloader.invalidate() } }

        let wrongDigest = String(repeating: "f", count: 64)
        let remoteURL = URL(string: "https://\(host)/Tampered.ipa")!
        let enqueued = try await queue.enqueueTransfer(
            bundleIdentifier: "com.example.tampered",
            appName: "Tampered",
            outcome: .installOnDevice,
            sourceURL: remoteURL,
            suggestedFilename: "Tampered.ipa",
            expectedSHA256: wrongDigest
        )

        do {
            _ = try await downloader.startDownload(
                transferID: enqueued.id,
                remoteURL: remoteURL,
                expectedSHA256: wrongDigest
            )
            Issue.record("Expected digest mismatch to fail closed.")
        } catch let error as VelaError {
            #expect(error.category == .archiveUnsafe)
            #expect(error.technicalCode == "TRANSFER_DIGEST_MISMATCH")
        }

        let finalRecord = await queue.transfer(id: enqueued.id)
        #expect(finalRecord?.job.stage == .failed)
        #expect(finalRecord?.committedArtifactID == nil)

        let stagingURL = root.appendingPathComponent(enqueued.stagingDirectoryRelativePath)
        #expect(!FileManager.default.fileExists(atPath: stagingURL.path))
    }

    @Test("Unknown Content-Length maps totalBytesExpectedToWrite <= 0 to nil indeterminate progress")
    func unknownContentLengthProducesIndeterminateProgress() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let host = "unknownlen-\(UUID().uuidString.prefix(8)).example.com"
        defer { MockDownloadURLProtocol.clear(host: host) }

        let chunk1 = Data(repeating: 0x11, count: 4096)
        let chunk2 = Data(repeating: 0x22, count: 4096)
        MockDownloadURLProtocol.register(
            host: host,
            route: .chunks(statusCode: 200, headers: [:], chunks: [chunk1, chunk2])
        )

        let queue = TransferQueueEngine(rootDirectory: root)
        let downloader = LiveTransferDownloader(transferQueue: queue, configuration: makeTestConfiguration())
        defer { Task { await downloader.invalidate() } }

        let remoteURL = URL(string: "https://\(host)/Stream.ipa")!
        let enqueued = try await queue.enqueueTransfer(
            bundleIdentifier: "com.example.stream",
            appName: "Stream",
            outcome: .signAndExport,
            sourceURL: remoteURL,
            suggestedFilename: "Stream.ipa",
            expectedTotalBytes: nil
        )

        let progressRecorder = ProgressRecorder()
        let completed = try await downloader.startDownload(
            transferID: enqueued.id,
            remoteURL: remoteURL
        ) { updated in
            progressRecorder.append(updated)
        }

        let observations = progressRecorder.snapshot()
        #expect(!observations.isEmpty)
        #expect(observations.allSatisfy { $0.job.progress.totalBytes == nil && $0.job.progress.isIndeterminate })
        #expect(observations.contains { $0.job.progress.bytesCompleted > 0 })
        #expect(completed.job.stage == .completed)
    }

    @Test("Redirect to loopback http://127.0.0.1 is blocked by P5 redirect protection")
    func redirectSSRFToLoopbackIsBlocked() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let host = "ssrf-\(UUID().uuidString.prefix(8)).example.com"
        defer { MockDownloadURLProtocol.clear(host: host) }
        MockDownloadURLProtocol.resetVisited()

        MockDownloadURLProtocol.register(
            host: host,
            route: .redirect(location: URL(string: "http://127.0.0.1/evil.ipa")!, statusCode: 302)
        )

        let queue = TransferQueueEngine(rootDirectory: root)
        let downloader = LiveTransferDownloader(transferQueue: queue, configuration: makeTestConfiguration())
        defer { Task { await downloader.invalidate() } }

        let remoteURL = URL(string: "https://\(host)/Redirect.ipa")!
        let enqueued = try await queue.enqueueTransfer(
            bundleIdentifier: "com.example.redirect",
            appName: "Redirect",
            outcome: .installOnDevice,
            sourceURL: remoteURL,
            suggestedFilename: "Redirect.ipa"
        )

        do {
            _ = try await downloader.startDownload(transferID: enqueued.id, remoteURL: remoteURL)
            Issue.record("Expected redirect to http://127.0.0.1 to be blocked.")
        } catch let error as VelaError {
            #expect(error.category == .networkBlocked)
            #expect(error.technicalCode == "REDIRECT_BLOCKED")
        }

        let visited = MockDownloadURLProtocol.visitedURLs()
        #expect(!visited.contains { $0.host == "127.0.0.1" })
        #expect(await queue.transfer(id: enqueued.id)?.job.stage == .failed)
    }

    @Test("Pause, mobile-data policy check, resume, and cancel lifecycle clean up resume.dat and staging")
    func pauseResumeAndCancelLifecycle() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let host = "lifecycle-\(UUID().uuidString.prefix(8)).example.com"
        defer { MockDownloadURLProtocol.clear(host: host) }

        let fullPayload = Data(repeating: 0xAB, count: 12_288)
        let firstChunk = Data(fullPayload.prefix(4_096))
        let firstChunkSignal = AsyncSignal()

        MockDownloadURLProtocol.register(
            host: host,
            route: .stallAfterFirstChunk(
                statusCode: 200,
                headers: ["Content-Length": "\(fullPayload.count)", "ETag": "\"v1\""],
                firstChunk: firstChunk,
                onChunkDelivered: { firstChunkSignal.signal() }
            )
        )

        let queue = TransferQueueEngine(rootDirectory: root)
        let downloader = LiveTransferDownloader(transferQueue: queue, configuration: makeTestConfiguration())
        defer { Task { await downloader.invalidate() } }

        let remoteURL = URL(string: "https://\(host)/PauseTest.ipa")!
        let enqueued = try await queue.enqueueTransfer(
            bundleIdentifier: "com.example.pausable",
            appName: "Pausable",
            outcome: .installOnDevice,
            sourceURL: remoteURL,
            suggestedFilename: "PauseTest.ipa",
            expectedTotalBytes: Int64(fullPayload.count),
            expectedSHA256: sha256Hex(fullPayload)
        )

        let downloadTask = Task {
            try await downloader.startDownload(transferID: enqueued.id, remoteURL: remoteURL)
        }

        await firstChunkSignal.wait()
        let paused = await downloader.pauseDownload(transferID: enqueued.id)
        #expect(paused?.job.stage == .queued)
        #expect(paused?.job.waitReason == .waitingForNetwork)

        do {
            _ = try await downloadTask.value
            Issue.record("Expected paused download task to throw CancellationError.")
        } catch is CancellationError {
            // Expected when paused cleanly.
        }

        // Verify mobile data policy blocks cellular resume when policy is wifiOnly.
        do {
            _ = try await downloader.resumeDownload(
                transferID: enqueued.id,
                networkPath: .cellular,
                policy: .wifiOnly
            )
            Issue.record("Expected wifiOnly policy to block cellular resume.")
        } catch let error as VelaError {
            #expect(error.technicalCode == "MOBILE_DATA_BLOCKED")
        }

        // Switch mock route to complete full payload and resume on Wi-Fi.
        MockDownloadURLProtocol.register(
            host: host,
            route: .chunks(
                statusCode: 200,
                headers: ["Content-Length": "\(fullPayload.count)"],
                chunks: [fullPayload]
            )
        )
        let resumed = try await downloader.resumeDownload(
            transferID: enqueued.id,
            networkPath: .wifi,
            policy: .wifiOnly
        )
        #expect(resumed.job.stage == .completed)
        #expect(resumed.committedArtifactID != nil)

        // Verify cancel deletes resume.dat and isolated staging directory cleanly.
        let cancelSignal = AsyncSignal()
        MockDownloadURLProtocol.register(
            host: host,
            route: .stallAfterFirstChunk(
                statusCode: 200,
                headers: ["Content-Length": "\(fullPayload.count)"],
                firstChunk: firstChunk,
                onChunkDelivered: { cancelSignal.signal() }
            )
        )
        let toCancel = try await queue.enqueueTransfer(
            bundleIdentifier: "com.example.cancelme",
            appName: "CancelMe",
            outcome: .installOnDevice,
            sourceURL: remoteURL,
            suggestedFilename: "CancelMe.ipa"
        )
        try await queue.storeResumeData(Data("fake-resume".utf8), for: toCancel.id)
        let cancelTask = Task {
            try await downloader.startDownload(transferID: toCancel.id, remoteURL: remoteURL)
        }
        await cancelSignal.wait()
        await downloader.cancelDownload(transferID: toCancel.id)
        _ = try? await cancelTask.value

        #expect(await queue.transfer(id: toCancel.id)?.job.stage == .cancelled)
        #expect(await queue.loadResumeData(for: toCancel.id) == nil)
        let cancelStagingURL = root.appendingPathComponent(toCancel.stagingDirectoryRelativePath)
        #expect(!FileManager.default.fileExists(atPath: cancelStagingURL.path))
    }

    @Test("HTTPSValidatedFeedFetcher blocks SSRF redirects, enforces byte cap, and returns ETag")
    func validatedFeedFetcherRedirectsCapAndETag() async throws {
        let hostA = "feed-a-\(UUID().uuidString.prefix(8)).example.com"
        let hostB = "feed-b-\(UUID().uuidString.prefix(8)).example.org"
        let hostBig = "feed-big-\(UUID().uuidString.prefix(8)).example.com"
        let hostSSRF = "feed-ssrf-\(UUID().uuidString.prefix(8)).example.com"
        defer {
            MockDownloadURLProtocol.clear(host: hostA)
            MockDownloadURLProtocol.clear(host: hostB)
            MockDownloadURLProtocol.clear(host: hostBig)
            MockDownloadURLProtocol.clear(host: hostSSRF)
        }

        let feedBody = Data("{\"name\":\"Redirected Feed\",\"apps\":[]}".utf8)
        MockDownloadURLProtocol.register(
            host: hostA,
            route: .redirect(location: URL(string: "https://\(hostB)/apps.json")!, statusCode: 302)
        )
        MockDownloadURLProtocol.register(
            host: hostB,
            route: .chunks(
                statusCode: 200,
                headers: ["ETag": "\"etag-42\"", "Content-Length": "\(feedBody.count)"],
                chunks: [feedBody]
            )
        )
        MockDownloadURLProtocol.register(
            host: hostBig,
            route: .chunks(
                statusCode: 200,
                headers: [:],
                chunks: [Data(repeating: 0x41, count: 3000)]
            )
        )
        MockDownloadURLProtocol.register(
            host: hostSSRF,
            route: .redirect(location: URL(string: "http://127.0.0.1/apps.json")!, statusCode: 302)
        )

        let fetcher = HTTPSValidatedFeedFetcher(
            configuration: makeTestConfiguration(),
            maxResponseBytes: 2048
        )

        let response = try await fetcher.fetchFeedResponse(from: URL(string: "https://\(hostA)/apps.json")!)
        #expect(response.statusCode == 200)
        #expect(response.finalURL.host == hostB)
        #expect(response.eTag == "\"etag-42\"")
        #expect(response.data == feedBody)

        do {
            _ = try await fetcher.fetchFeedData(from: URL(string: "https://\(hostBig)/apps.json")!)
            Issue.record("Expected oversized feed response to fail.")
        } catch let error as VelaError {
            #expect(error.technicalCode == "HTTP_RESPONSE_TOO_LARGE")
        }

        do {
            _ = try await fetcher.fetchFeedData(from: URL(string: "https://\(hostSSRF)/apps.json")!)
            Issue.record("Expected SSRF redirect to fail.")
        } catch let error as VelaError {
            #expect(error.technicalCode == "REDIRECT_BLOCKED")
        }
    }
}
