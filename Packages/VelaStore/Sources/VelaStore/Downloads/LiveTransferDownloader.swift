import Foundation
import os
import VelaCore

/// Streaming O(1)-memory HTTPS transfer downloader backed by `URLSessionDownloadTask`.
/// Enforces P5 redirect safety, honest indeterminate progress when `Content-Length` is unknown,
/// throttled progress callbacks, pause/resume via `resume.dat`, and synchronous temp-file handoff.
public actor LiveTransferDownloader {
    public nonisolated let transferQueue: TransferQueueEngine

    private let session: URLSession
    private let delegateBridge: DownloadDelegateBridge
    private var activeTasks: [UUID: (task: URLSessionDownloadTask, taskID: Int)] = [:]

    public static func defaultSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return config
    }

    public init(
        transferQueue: TransferQueueEngine,
        configuration: URLSessionConfiguration = LiveTransferDownloader.defaultSessionConfiguration()
    ) {
        self.transferQueue = transferQueue
        let copied = (configuration.copy() as? URLSessionConfiguration) ?? configuration
        let bridge = DownloadDelegateBridge(transferQueue: transferQueue)
        self.delegateBridge = bridge
        self.session = URLSession(configuration: copied, delegate: bridge, delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    public func invalidate() { session.invalidateAndCancel() }

    public func startDownload(
        transferID: UUID,
        remoteURL: URL,
        expectedSHA256: String? = nil,
        approvedHosts: Set<String>? = nil,
        onProgress: (@Sendable (TransferRecord) -> Void)? = nil
    ) async throws -> TransferRecord {
        let validated = try EndpointValidator.validateExternalHTTPS(remoteURL)
        guard let record = await transferQueue.transfer(id: transferID) else {
            throw VelaError.archiveUnsafe(stage: "transfer_download", summary: "Transfer record not found.", code: "TRANSFER_NOT_FOUND")
        }
        let stagingDir = try SafePath.resolve(relativePath: record.stagingDirectoryRelativePath, inside: transferQueue.rootDirectory).resolvedURL
        let task = session.downloadTask(with: Self.makeRequest(for: validated.url))
        return try await executeDownloadTask(
            task, transferID: transferID, stagingDir: stagingDir,
            expectedSHA256: expectedSHA256 ?? record.provenance.expectedSHA256,
            approvedHosts: approvedHosts, onProgress: onProgress
        )
    }

    public func pauseDownload(transferID: UUID) async -> TransferRecord? {
        guard let active = activeTasks[transferID] else { return await transferQueue.transfer(id: transferID) }
        let pendingProgress = delegateBridge.markPausedAndGetPendingProgress(taskID: active.taskID)
        let bytesFromTask = active.task.countOfBytesReceived
        let expectedFromTask: Int64? = active.task.countOfBytesExpectedToWrite > 0 ? active.task.countOfBytesExpectedToWrite : nil
        let resumeData = await active.task.cancelByProducingResumeData()
        await pendingProgress?.value

        let currentRecord = await transferQueue.transfer(id: transferID)
        let completedBytes = max(bytesFromTask, currentRecord?.job.progress.bytesCompleted ?? 0)
        let totalBytes = expectedFromTask ?? currentRecord?.job.progress.totalBytes
        if activeTasks[transferID]?.taskID == active.taskID { activeTasks.removeValue(forKey: transferID) }
        return try? await transferQueue.markPaused(
            transferID: transferID, completedBytes: completedBytes, totalBytes: totalBytes, resumeData: resumeData
        )
    }

    public func resumeDownload(
        transferID: UUID,
        networkPath: NetworkPathKind,
        policy: MobileDataPolicy,
        approvedHosts: Set<String>? = nil,
        onProgress: (@Sendable (TransferRecord) -> Void)? = nil
    ) async throws -> TransferRecord {
        guard let record = await transferQueue.transfer(id: transferID),
              let action = await transferQueue.resolveResumeAction(for: transferID, mobileDataPolicy: policy, networkPath: networkPath) else {
            throw VelaError.archiveUnsafe(stage: "transfer_resume", summary: "Transfer record not found.", code: "TRANSFER_NOT_FOUND")
        }
        let stagingDir = try SafePath.resolve(relativePath: record.stagingDirectoryRelativePath, inside: transferQueue.rootDirectory).resolvedURL

        let task: URLSessionDownloadTask
        switch action {
        case .blockedByMobileDataPolicy(let reason):
            throw VelaError.networkBlocked(stage: "transfer_resume", summary: reason, code: "MOBILE_DATA_BLOCKED")
        case .resume:
            if let resumeData = await transferQueue.loadResumeData(for: transferID), !resumeData.isEmpty {
                await transferQueue.clearResumeData(for: transferID)
                task = session.downloadTask(withResumeData: resumeData)
            } else {
                task = session.downloadTask(with: Self.makeRequest(for: try EndpointValidator.validateExternalHTTPS(record.provenance.originalURL).url))
            }
        case .restart:
            await transferQueue.clearResumeData(for: transferID)
            task = session.downloadTask(with: Self.makeRequest(for: try EndpointValidator.validateExternalHTTPS(record.provenance.originalURL).url))
        }

        return try await executeDownloadTask(
            task, transferID: transferID, stagingDir: stagingDir,
            expectedSHA256: record.provenance.expectedSHA256, approvedHosts: approvedHosts, onProgress: onProgress
        )
    }

    public func cancelDownload(transferID: UUID) async {
        if let active = activeTasks.removeValue(forKey: transferID) {
            delegateBridge.markCancelled(taskID: active.taskID)
            active.task.cancel()
        }
        await transferQueue.clearResumeData(for: transferID)
        _ = try? await transferQueue.cancelTransfer(transferID)
    }

    private func executeDownloadTask(
        _ task: URLSessionDownloadTask, transferID: UUID, stagingDir: URL,
        expectedSHA256: String?, approvedHosts: Set<String>?, onProgress: (@Sendable (TransferRecord) -> Void)?
    ) async throws -> TransferRecord {
        let taskID = task.taskIdentifier
        activeTasks[transferID] = (task, taskID)
        defer { if activeTasks[transferID]?.taskID == taskID { activeTasks.removeValue(forKey: transferID) } }

        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    task.cancel()
                    continuation.resume(returning: DownloadTaskOutcome.cancelled(pendingProgress: nil))
                    return
                }
                delegateBridge.register(
                    taskID: taskID, transferID: transferID, stagingDirectory: stagingDir,
                    approvedHosts: approvedHosts, onProgress: onProgress, continuation: continuation
                )
                task.resume()
            }
        } onCancel: { task.cancel() }

        switch outcome {
        case .finished(let tempFileURL, let pending):
            await pending?.value
            return try await transferQueue.commitDownloadedFile(transferID: transferID, tempFileURL: tempFileURL, expectedSHA256: expectedSHA256)
        case .paused(let pending), .cancelled(let pending):
            await pending?.value
            throw CancellationError()
        case .failed(let error, let resumeData, let pending):
            await pending?.value
            if let resumeData, !resumeData.isEmpty { try? await transferQueue.storeResumeData(resumeData, for: transferID) }
            let velaErr = error as? VelaError
            _ = try? await transferQueue.markFailed(transferID: transferID, message: velaErr?.userSummary ?? error.localizedDescription, error: velaErr)
            throw error
        }
    }

    private static func makeRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        return request
    }
}

private enum DownloadTaskOutcome: Sendable {
    case finished(tempFileURL: URL, pendingProgress: Task<Void, Never>?)
    case paused(pendingProgress: Task<Void, Never>?)
    case cancelled(pendingProgress: Task<Void, Never>?)
    case failed(error: any Error, resumeData: Data?, pendingProgress: Task<Void, Never>?)
}

private struct ActiveDownloadEntry: Sendable {
    let transferID: UUID
    let stagingDirectory: URL
    let approvedHosts: Set<String>?
    let onProgress: (@Sendable (TransferRecord) -> Void)?
    let continuation: CheckedContinuation<DownloadTaskOutcome, Never>
    var lastReportedUptime: TimeInterval = 0
    var lastReportedBytes: Int64 = 0
    var movedTempFileURL: URL?
    var httpStatusCode: Int?
    var moveError: (any Error)?
    var blockedRedirectReason: String?
    var wasPaused = false
    var wasCancelledByUser = false
    var pendingProgressTask: Task<Void, Never>?
}

private final class DownloadDelegateBridge: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private static let minThrottleInterval: TimeInterval = 0.15
    private static let minThrottleBytes: Int64 = 262_144

    private let transferQueue: TransferQueueEngine
    private let lock = OSAllocatedUnfairLock(initialState: [Int: ActiveDownloadEntry]())

    init(transferQueue: TransferQueueEngine) {
        self.transferQueue = transferQueue
        super.init()
    }

    func register(
        taskID: Int, transferID: UUID, stagingDirectory: URL, approvedHosts: Set<String>?,
        onProgress: (@Sendable (TransferRecord) -> Void)?, continuation: CheckedContinuation<DownloadTaskOutcome, Never>
    ) {
        lock.withLock {
            $0[taskID] = ActiveDownloadEntry(
                transferID: transferID, stagingDirectory: stagingDirectory,
                approvedHosts: approvedHosts, onProgress: onProgress, continuation: continuation
            )
        }
    }

    func markPausedAndGetPendingProgress(taskID: Int) -> Task<Void, Never>? {
        lock.withLock { tasks in
            tasks[taskID]?.wasPaused = true
            return tasks[taskID]?.pendingProgressTask
        }
    }

    func markCancelled(taskID: Int) { lock.withLock { $0[taskID]?.wasCancelledByUser = true } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let approvedHosts = lock.withLock { $0[task.taskIdentifier]?.approvedHosts }
        guard let previousURL = response.url ?? task.currentRequest?.url ?? task.originalRequest?.url,
              let destinationURL = request.url else {
            blockRedirect(task: task, reason: "Redirect was missing a valid URL.", completionHandler: completionHandler)
            return
        }
        let decision = EndpointValidator.evaluateRedirect(from: previousURL, to: destinationURL, approvedHosts: approvedHosts)
        guard decision.allowed else {
            blockRedirect(task: task, reason: decision.reason ?? "Redirect destination failed HTTPS safety validation.", completionHandler: completionHandler)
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
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        let normalizedTotal: Int64? = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        let nowMono = ProcessInfo.processInfo.systemUptime
        let queue = transferQueue

        lock.withLock { tasks in
            guard var entry = tasks[downloadTask.taskIdentifier],
                  !entry.wasPaused, !entry.wasCancelledByUser, entry.blockedRedirectReason == nil else { return }
            let isFirst = entry.lastReportedUptime == 0 && entry.lastReportedBytes == 0
            let isFinal = normalizedTotal.map { totalBytesWritten >= $0 } ?? false
            let due = (nowMono - entry.lastReportedUptime) >= Self.minThrottleInterval
                || (totalBytesWritten - entry.lastReportedBytes) >= Self.minThrottleBytes
            guard isFirst || isFinal || due else { return }

            entry.lastReportedUptime = nowMono
            entry.lastReportedBytes = totalBytesWritten
            let prevTask = entry.pendingProgressTask
            let transferID = entry.transferID
            let progressHandler = entry.onProgress
            entry.pendingProgressTask = Task {
                await prevTask?.value
                if let updated = await queue.recordDownloadProgress(
                    transferID: transferID, completedBytes: totalBytesWritten, totalBytes: normalizedTotal
                ) {
                    progressHandler?(updated)
                }
            }
            tasks[downloadTask.taskIdentifier] = entry
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let statusCode = (downloadTask.response as? HTTPURLResponse)?.statusCode
        let snapshot = lock.withLock { tasks -> (stagingDir: URL, shouldMove: Bool)? in
            guard var entry = tasks[downloadTask.taskIdentifier] else { return nil }
            entry.httpStatusCode = statusCode
            tasks[downloadTask.taskIdentifier] = entry
            let statusOK = statusCode.map { (200...299).contains($0) } ?? true
            return (entry.stagingDirectory, statusOK && entry.blockedRedirectReason == nil && !entry.wasPaused && !entry.wasCancelledByUser)
        }
        guard let snapshot, snapshot.shouldMove else { return }

        // Synchronously move the downloaded file before returning so the OS cannot delete `location`.
        let safeTempURL = snapshot.stagingDirectory.appendingPathComponent("download-\(UUID().uuidString).tmp")
        do {
            try FileManager.default.createDirectory(at: snapshot.stagingDirectory, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: safeTempURL)
            lock.withLock { $0[downloadTask.taskIdentifier]?.movedTempFileURL = safeTempURL }
        } catch {
            lock.withLock { $0[downloadTask.taskIdentifier]?.moveError = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let entry = lock.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
        entry.continuation.resume(returning: resolveOutcome(entry: entry, error: error))
    }

    private func resolveOutcome(entry: ActiveDownloadEntry, error: (any Error)?) -> DownloadTaskOutcome {
        let pending = entry.pendingProgressTask
        let discardTemp = { _ = AtomicFileStore.removeDisposableFile(at: entry.movedTempFileURL, preservedPreviousGoodFile: true) }
        if let reason = entry.blockedRedirectReason {
            discardTemp()
            return .failed(error: VelaError.networkBlocked(stage: "transfer_download", summary: reason, code: "REDIRECT_BLOCKED"), resumeData: nil, pendingProgress: pending)
        }
        if entry.wasPaused { discardTemp(); return .paused(pendingProgress: pending) }
        if entry.wasCancelledByUser { discardTemp(); return .cancelled(pendingProgress: pending) }
        if let error {
            discardTemp()
            if let urlError = error as? URLError, urlError.code == .cancelled { return .cancelled(pendingProgress: pending) }
            let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            return .failed(error: error, resumeData: resumeData, pendingProgress: pending)
        }
        if let code = entry.httpStatusCode, !(200...299).contains(code) {
            discardTemp()
            let err = VelaError.networkBlocked(stage: "transfer_download", summary: "Server returned HTTP \(code) while downloading.", code: "TRANSFER_HTTP_\(code)")
            return .failed(error: err, resumeData: nil, pendingProgress: pending)
        }
        if let moveError = entry.moveError { return .failed(error: moveError, resumeData: nil, pendingProgress: pending) }
        guard let movedURL = entry.movedTempFileURL else {
            let err = VelaError.networkBlocked(stage: "transfer_download", summary: "Download completed without a readable payload file.", code: "TRANSFER_MISSING_TEMP_FILE")
            return .failed(error: err, resumeData: nil, pendingProgress: pending)
        }
        return .finished(tempFileURL: movedURL, pendingProgress: pending)
    }

    private func blockRedirect(task: URLSessionTask, reason: String, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        lock.withLock { $0[task.taskIdentifier]?.blockedRedirectReason = reason }
        completionHandler(nil)
        task.cancel()
    }
}
