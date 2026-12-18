import CryptoKit
import Foundation
import VelaCore

/// Handles isolated staging file I/O, O(1)-memory streaming SHA-256 verification,
/// resume-data persistence, digest-addressed artifact reads, and disposable cleanup.
enum TransferArtifactStorage: Sendable {
    static func createStagingDirectory(relativePath: String, inside rootDirectory: URL) throws -> SafePath {
        let stagingSafe = try SafePath.resolve(relativePath: relativePath, inside: rootDirectory)
        try FileManager.default.createDirectory(at: stagingSafe.resolvedURL, withIntermediateDirectories: true)
        return stagingSafe
    }

    static func writeStagedPayload(_ data: Data, relativePath: String, inside rootDirectory: URL) throws {
        let filePath = try SafePath.resolve(relativePath: relativePath, inside: rootDirectory)
        try FileManager.default.createDirectory(
            at: filePath.resolvedURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: filePath.resolvedURL, options: [.atomic])
    }

    static func verifyAndReadStagedPayload(
        relativePath: String,
        inside rootDirectory: URL,
        expectedSHA256: String?
    ) throws -> (data: Data, sha256: String, digestStatus: DigestVerificationStatus) {
        let stagedSafe = try SafePath.resolve(relativePath: relativePath, inside: rootDirectory)
        let stagedData = try Data(contentsOf: stagedSafe.resolvedURL)
        let sha256 = SHA256.hash(data: stagedData).map { String(format: "%02x", $0) }.joined()
        let digestStatus = SourceTrustEvaluator.evaluateDigest(
            calculatedSHA256: sha256, feedDeclaredSHA256: expectedSHA256
        )
        return (stagedData, sha256, digestStatus)
    }

    static func resumeDataRelativePath(for stagingDirectoryRelativePath: String) -> String {
        "\(stagingDirectoryRelativePath)/resume.dat"
    }

    static func storeResumeData(_ data: Data?, stagingDirectoryRelativePath: String, inside rootDirectory: URL) throws {
        let relPath = resumeDataRelativePath(for: stagingDirectoryRelativePath)
        let safePath = try SafePath.resolve(relativePath: relPath, inside: rootDirectory)
        guard let data, !data.isEmpty else {
            _ = AtomicFileStore.removeDisposableFile(at: safePath.resolvedURL, preservedPreviousGoodFile: true)
            return
        }
        try FileManager.default.createDirectory(
            at: safePath.resolvedURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        #if os(iOS)
        try data.write(to: safePath.resolvedURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: safePath.resolvedURL, options: [.atomic])
        #endif
    }

    static func loadResumeData(stagingDirectoryRelativePath: String, inside rootDirectory: URL) -> Data? {
        let relPath = resumeDataRelativePath(for: stagingDirectoryRelativePath)
        guard let safePath = try? SafePath.resolve(relativePath: relPath, inside: rootDirectory),
              FileManager.default.fileExists(atPath: safePath.resolvedURL.path),
              let data = try? Data(contentsOf: safePath.resolvedURL),
              !data.isEmpty else { return nil }
        return data
    }

    static func clearResumeData(stagingDirectoryRelativePath: String, inside rootDirectory: URL) {
        let relPath = resumeDataRelativePath(for: stagingDirectoryRelativePath)
        if let safePath = try? SafePath.resolve(relativePath: relPath, inside: rootDirectory) {
            _ = AtomicFileStore.removeDisposableFile(at: safePath.resolvedURL, preservedPreviousGoodFile: true)
        }
    }

    static func moveFileIntoStaging(from tempFileURL: URL, stagedFileRelativePath: String, inside rootDirectory: URL) throws -> SafePath {
        let stagedSafe = try SafePath.resolve(relativePath: stagedFileRelativePath, inside: rootDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: stagedSafe.resolvedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: stagedSafe.resolvedURL.path) {
            try fm.removeItem(at: stagedSafe.resolvedURL)
        }
        try fm.moveItem(at: tempFileURL, to: stagedSafe.resolvedURL)
        return stagedSafe
    }

    static func verifyStagedFileStreaming(
        relativePath: String,
        inside rootDirectory: URL,
        expectedSHA256: String?
    ) throws -> (sha256: String, byteCount: Int64, digestStatus: DigestVerificationStatus) {
        let stagedSafe = try SafePath.resolve(relativePath: relativePath, inside: rootDirectory)
        let sha256 = try ArchiveSafetyValidator.streamingSHA256(of: stagedSafe.resolvedURL)
        let attrs = try FileManager.default.attributesOfItem(atPath: stagedSafe.resolvedURL.path)
        let byteCount = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let digestStatus = SourceTrustEvaluator.evaluateDigest(
            calculatedSHA256: sha256, feedDeclaredSHA256: expectedSHA256
        )
        return (sha256, byteCount, digestStatus)
    }

    static func moveVerifiedFileToCommitted(
        stagedRelativePath: String,
        committedRelativePath: String,
        inside rootDirectory: URL
    ) throws {
        let stagedSafe = try SafePath.resolve(relativePath: stagedRelativePath, inside: rootDirectory)
        let committedSafe = try SafePath.resolve(relativePath: committedRelativePath, inside: rootDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: committedSafe.resolvedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: committedSafe.resolvedURL.path) {
            _ = try fm.replaceItemAt(
                committedSafe.resolvedURL, withItemAt: stagedSafe.resolvedURL,
                backupItemName: nil, options: .usingNewMetadataOnly
            )
        } else {
            try fm.moveItem(at: stagedSafe.resolvedURL, to: committedSafe.resolvedURL)
        }
        #if os(iOS)
        try? fm.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: committedSafe.resolvedURL.path
        )
        #endif
    }

    static func committedFileURL(artifact: CommittedArtifactRecord, inside rootDirectory: URL) throws -> URL {
        try SafePath.resolve(relativePath: artifact.committedRelativePath, inside: rootDirectory).resolvedURL
    }

    static func readCommittedData(artifact: CommittedArtifactRecord, inside rootDirectory: URL) throws -> Data {
        let safePath = try SafePath.resolve(relativePath: artifact.committedRelativePath, inside: rootDirectory)
        return try Data(contentsOf: safePath.resolvedURL)
    }

    static func exportCommittedData(artifact: CommittedArtifactRecord, inside rootDirectory: URL, to destinationURL: URL) throws -> URL {
        let data = try readCommittedData(artifact: artifact, inside: rootDirectory)
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destinationURL, options: [.atomic])
        return destinationURL
    }
}

/// O(1)-memory streaming download, resume-data, pause/failure, and verified file-commit APIs on `TransferQueueEngine`.
extension TransferQueueEngine {
    /// Updates live streaming download progress in memory; maps `totalBytes <= 0` to `nil` (indeterminate).
    @discardableResult
    public func recordDownloadProgress(
        transferID: UUID,
        completedBytes: Int64,
        totalBytes: Int64?,
        now: Date = Date()
    ) async -> TransferRecord? {
        guard var record = transfers[transferID], !record.job.stage.isTerminal else { return nil }
        let progress = Self.progressSnapshot(completedBytes: completedBytes, totalBytes: totalBytes)
        record.job = record.job.transitioning(to: .downloading, progress: progress, at: now)
        transfers[transferID] = record
        return record
    }

    public func storeResumeData(_ data: Data?, for transferID: UUID) throws {
        guard var record = transfers[transferID] else {
            throw VelaError.archiveUnsafe(stage: "transfer_resume", summary: "Transfer not found.", code: "TRANSFER_NOT_FOUND")
        }
        try TransferArtifactStorage.storeResumeData(
            data, stagingDirectoryRelativePath: record.stagingDirectoryRelativePath, inside: rootDirectory
        )
        record.hasServerResumeData = (data.map { !$0.isEmpty } ?? false)
        transfers[transferID] = record
    }

    public func loadResumeData(for transferID: UUID) -> Data? {
        guard let record = transfers[transferID] else { return nil }
        return TransferArtifactStorage.loadResumeData(
            stagingDirectoryRelativePath: record.stagingDirectoryRelativePath, inside: rootDirectory
        )
    }

    public func clearResumeData(for transferID: UUID) {
        guard var record = transfers[transferID] else { return }
        TransferArtifactStorage.clearResumeData(
            stagingDirectoryRelativePath: record.stagingDirectoryRelativePath, inside: rootDirectory
        )
        record.hasServerResumeData = false
        record.resumableByteOffset = 0
        transfers[transferID] = record
    }

    @discardableResult
    public func markPaused(
        transferID: UUID,
        completedBytes: Int64,
        totalBytes: Int64?,
        resumeData: Data?,
        now: Date = Date()
    ) async throws -> TransferRecord? {
        guard var record = transfers[transferID], !record.job.stage.isTerminal else { return nil }
        try TransferArtifactStorage.storeResumeData(
            resumeData, stagingDirectoryRelativePath: record.stagingDirectoryRelativePath, inside: rootDirectory
        )
        let hasResume = resumeData.map { !$0.isEmpty } ?? false
        record.hasServerResumeData = hasResume
        record.resumableByteOffset = hasResume ? max(0, completedBytes) : 0
        let progress = Self.progressSnapshot(completedBytes: completedBytes, totalBytes: totalBytes)
        record.job = record.job.transitioning(to: .queued, waitReason: .waitingForNetwork, progress: progress, at: now)
        transfers[transferID] = record
        try await persistJournal(at: now)
        return record
    }

    @discardableResult
    public func markFailed(
        transferID: UUID,
        message: String,
        error: VelaError? = nil,
        now: Date = Date()
    ) async throws -> TransferRecord? {
        guard var record = transfers[transferID],
              record.job.stage != .cancelled, record.job.stage != .completed else { return nil }
        let resolvedError = error ?? VelaError(
            category: .networkBlocked, stage: "transfer_download", userSummary: message,
            correctiveAction: "Check your connection and retry the download.",
            technicalCode: "TRANSFER_FAILED", isRetryable: true
        )
        record.job = record.job.transitioning(to: .failed, error: resolvedError, at: now)
        transfers[transferID] = record
        try await persistJournal(at: now)
        return record
    }

    /// Moves a downloaded temp file into staging, verifies SHA-256 in O(1) memory,
    /// fails closed & deletes staging payload on mismatch, or commits atomically by digest.
    public func commitDownloadedFile(
        transferID: UUID,
        tempFileURL: URL,
        expectedSHA256: String? = nil,
        now: Date = Date()
    ) async throws -> TransferRecord {
        guard var record = transfers[transferID] else {
            _ = AtomicFileStore.removeDisposableFile(at: tempFileURL, preservedPreviousGoodFile: true)
            throw VelaError.archiveUnsafe(stage: "transfer_commit", summary: "Transfer not found.", code: "TRANSFER_NOT_FOUND")
        }
        if record.job.stage == .cancelled {
            _ = AtomicFileStore.removeDisposableFile(at: tempFileURL, preservedPreviousGoodFile: true)
            throw VelaError(
                category: .cancelled, stage: "transfer_commit", userSummary: "Download was cancelled.",
                correctiveAction: "Start the download again if needed.", technicalCode: "TRANSFER_CANCELLED", isRetryable: true
            )
        }
        if record.job.stage == .completed {
            _ = AtomicFileStore.removeDisposableFile(at: tempFileURL, preservedPreviousGoodFile: true)
            return record
        }

        record.job = record.job.transitioning(to: .verifying, at: now)
        transfers[transferID] = record
        do {
            _ = try TransferArtifactStorage.moveFileIntoStaging(
                from: tempFileURL, stagedFileRelativePath: record.stagedFileRelativePath, inside: rootDirectory
            )
        } catch {
            _ = AtomicFileStore.removeDisposableFile(at: tempFileURL, preservedPreviousGoodFile: true)
            _ = try? await markFailed(transferID: transferID, message: "Could not stage downloaded file.", now: now)
            throw error
        }

        let targetDigest = expectedSHA256 ?? record.provenance.expectedSHA256
        let verified = try TransferArtifactStorage.verifyStagedFileStreaming(
            relativePath: record.stagedFileRelativePath, inside: rootDirectory, expectedSHA256: targetDigest
        )
        if case .mismatch(let calculated, let expected) = verified.digestStatus {
            throw try await failDigestMismatch(
                transferID: transferID, record: record, calculated: calculated, expected: expected,
                removeStaging: true, now: now
            )
        }

        let committedRelPath = "artifacts/\(verified.sha256).ipa"
        try TransferArtifactStorage.moveVerifiedFileToCommitted(
            stagedRelativePath: record.stagedFileRelativePath,
            committedRelativePath: committedRelPath, inside: rootDirectory
        )
        guard let result = try await finalizeCommit(
            transferID: transferID, expectedGeneration: record.generationToken,
            sha256: verified.sha256, byteCount: verified.byteCount,
            digestStatus: verified.digestStatus, committedRelPath: committedRelPath, now: now
        ) else {
            throw VelaError(
                category: .cancelled, stage: "transfer_commit", userSummary: "Download was cancelled before commit.",
                correctiveAction: "Start the download again if needed.", technicalCode: "TRANSFER_CANCELLED", isRetryable: true
            )
        }
        return result.record
    }

    public func committedArtifactFileURL(id artifactID: UUID) throws -> URL {
        guard let artifact = committedArtifacts[artifactID] else {
            throw VelaError.archiveUnsafe(stage: "artifact_read", summary: "Committed artifact not found.", code: "ARTIFACT_NOT_FOUND")
        }
        return try TransferArtifactStorage.committedFileURL(artifact: artifact, inside: rootDirectory)
    }
}
