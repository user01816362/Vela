import Foundation
import VelaCore

/// Transfer queue actor providing per-transfer isolated staging directories (P2),
/// Hide vs Cancel & non-cancellable handoff semantics (P3), session-local task identity
/// and generation guards (P4), redirect & digest enforcement (P5), O(1)-memory streaming
/// verification/commits, and crash-safe atomic journaling with tolerant cleanup (P8).
public actor TransferQueueEngine {
    public nonisolated let rootDirectory: URL
    public nonisolated let sessionID: UUID

    let journalStore: AtomicFileStore
    private let journalRelativePath: String
    var transfers: [UUID: TransferRecord] = [:]
    var committedArtifacts: [UUID: CommittedArtifactRecord] = [:]
    private var generationCounter: UInt64 = 0
    private var nextSessionTaskID: Int = 1

    public init(
        rootDirectory: URL,
        sessionID: UUID = UUID(),
        journalRelativePath: String = "Journal/transfer-queue.json"
    ) {
        self.rootDirectory = rootDirectory.standardizedFileURL
        self.sessionID = sessionID
        self.journalStore = AtomicFileStore(rootDirectory: rootDirectory)
        self.journalRelativePath = journalRelativePath
    }

    @discardableResult
    public func restoreJournal() async throws -> TransferQueueJournal? {
        let loaded = try await journalStore.load(TransferQueueJournal.self, from: journalRelativePath)
        guard let journal = loaded.value else { return nil }
        for record in journal.transfers {
            transfers[record.id] = record
            if record.generationToken > generationCounter { generationCounter = record.generationToken }
        }
        for artifact in journal.committedArtifacts {
            committedArtifacts[artifact.id] = artifact
        }
        return journal
    }

    public func enqueueTransfer(
        bundleIdentifier: String,
        appName: String,
        outcome: IntendedOutcome,
        sourceURL: URL,
        suggestedFilename: String,
        expectedTotalBytes: Int64? = nil,
        expectedSHA256: String? = nil,
        accountID: String? = nil,
        sourceID: String? = nil,
        teamID: String? = nil,
        now: Date = Date()
    ) async throws -> TransferRecord {
        let validated = try EndpointValidator.validateExternalHTTPS(sourceURL)
        let transferID = UUID()
        generationCounter &+= 1
        let taskID = nextSessionTaskID
        nextSessionTaskID += 1

        let stagingDirRel = "staging/\(transferID.uuidString)"
        let stagedFileRel = "\(stagingDirRel)/payload.part"
        _ = try TransferArtifactStorage.createStagingDirectory(relativePath: stagingDirRel, inside: rootDirectory)

        let progress = Self.progressSnapshot(completedBytes: 0, totalBytes: expectedTotalBytes)
        let job = JobRecord(
            id: transferID, bundleIdentifier: bundleIdentifier, appName: appName,
            outcome: outcome, stage: .queued, accountID: accountID, teamID: teamID,
            progress: progress, isCancellable: true, startedAt: now, updatedAt: now
        )
        let provenance = TransferProvenance(
            accountID: accountID, sourceID: sourceID, sourceDomain: validated.host,
            originalURL: validated.url, expectedSHA256: expectedSHA256,
            suggestedDisplayName: suggestedFilename
        )
        let record = TransferRecord(
            id: transferID, sessionID: sessionID, sessionTaskID: taskID,
            generationToken: generationCounter, stagingDirectoryRelativePath: stagingDirRel,
            stagedFileRelativePath: stagedFileRel, job: job, provenance: provenance
        )
        transfers[transferID] = record
        try await persistJournal(at: now)
        return record
    }

    public func writeStagedBytes(
        _ data: Data,
        for transferID: UUID,
        sessionID incomingSessionID: UUID? = nil,
        generationToken incomingGeneration: UInt64? = nil,
        totalBytes: Int64? = nil,
        now: Date = Date()
    ) async throws -> TransferRecord? {
        guard var record = transfers[transferID], !record.job.stage.isTerminal else { return nil }
        if let incomingSessionID, incomingSessionID != record.sessionID { return nil }
        if let incomingGeneration, incomingGeneration != record.generationToken { return nil }

        try TransferArtifactStorage.writeStagedPayload(
            data, relativePath: record.stagedFileRelativePath, inside: rootDirectory
        )
        let resolvedTotal = totalBytes ?? record.job.progress.totalBytes
        let progress = Self.progressSnapshot(completedBytes: Int64(data.count), totalBytes: resolvedTotal)
        record.job = record.job.transitioning(to: .downloading, progress: progress, at: now)
        transfers[transferID] = record
        try await persistJournal(at: now)
        return record
    }

    public func evaluateRedirect(
        for transferID: UUID,
        to destinationURL: URL,
        approvedHosts: Set<String>? = nil
    ) -> RedirectDecision? {
        guard let record = transfers[transferID] else { return nil }
        return SourceTrustEvaluator.validateDownloadRedirect(
            from: record.provenance.originalURL, to: destinationURL, approvedHosts: approvedHosts
        )
    }

    public func hideActivityRow(for transferID: UUID) async throws -> TransferRecord? {
        guard var record = transfers[transferID] else { return nil }
        record.isHiddenFromActivityTray = true
        transfers[transferID] = record
        try await persistJournal(at: Date())
        return record
    }

    public func showActivityRow(for transferID: UUID) async throws -> TransferRecord? {
        guard var record = transfers[transferID] else { return nil }
        record.isHiddenFromActivityTray = false
        transfers[transferID] = record
        try await persistJournal(at: Date())
        return record
    }

    public func transitionStage(
        for transferID: UUID,
        to newStage: JobStage,
        waitReason: JobWaitReason = .none,
        error: VelaError? = nil,
        now: Date = Date()
    ) async throws -> TransferRecord? {
        guard var record = transfers[transferID], record.job.stage != .cancelled else { return nil }
        record.job = record.job.transitioning(to: newStage, waitReason: waitReason, error: error, at: now)
        transfers[transferID] = record
        try await persistJournal(at: now)
        return record
    }

    public func cancelTransfer(_ transferID: UUID, now: Date = Date()) async throws -> TransferCancelOutcome {
        guard var record = transfers[transferID] else { return .notFound(transferID: transferID) }
        guard record.job.isCancellable, record.job.stage.allowsCancellation else {
            return .notCancellable(
                transferID: transferID, stage: record.job.stage,
                reason: "This transfer has reached \(record.job.stage.rawValue) and can no longer be safely cancelled."
            )
        }
        record.job = record.job.transitioning(to: .cancelled, at: now)
        record.hasServerResumeData = false
        record.resumableByteOffset = 0
        transfers[transferID] = record
        let cleanupReport = await journalStore.removeDisposableFile(
            at: record.stagingDirectoryRelativePath, preservedPreviousGoodFile: true
        )
        try await persistJournal(at: now)
        return .cancelled(transferID: transferID, cleanupReport: cleanupReport)
    }

    public func pauseTransfer(
        _ transferID: UUID,
        serverResumeDataAvailable: Bool,
        resumableByteOffset: Int64,
        now: Date = Date()
    ) async throws -> TransferRecord? {
        guard var record = transfers[transferID], !record.job.stage.isTerminal else { return nil }
        record.hasServerResumeData = serverResumeDataAvailable && resumableByteOffset > 0
        record.resumableByteOffset = serverResumeDataAvailable ? max(0, resumableByteOffset) : 0
        record.job = record.job.transitioning(to: .queued, waitReason: .waitingForNetwork, at: now)
        transfers[transferID] = record
        try await persistJournal(at: now)
        return record
    }

    public func resolveResumeAction(
        for transferID: UUID,
        mobileDataPolicy: MobileDataPolicy,
        networkPath: NetworkPathKind
    ) -> TransferResumeAction? {
        transfers[transferID]?.resumeAction(mobileDataPolicy: mobileDataPolicy, networkPath: networkPath)
    }

    public func commitStagedTransfer(
        _ transferID: UUID,
        sessionID incomingSessionID: UUID? = nil,
        generationToken incomingGeneration: UInt64? = nil,
        now: Date = Date()
    ) async throws -> CommittedArtifactRecord? {
        guard let record = transfers[transferID] else { return nil }
        if record.job.stage == .cancelled || record.job.stage == .completed { return nil }
        if let incomingSessionID, incomingSessionID != record.sessionID { return nil }
        if let incomingGeneration, incomingGeneration != record.generationToken { return nil }

        let verified = try TransferArtifactStorage.verifyStagedFileStreaming(
            relativePath: record.stagedFileRelativePath, inside: rootDirectory,
            expectedSHA256: record.provenance.expectedSHA256
        )
        if case .mismatch(let calculated, let expected) = verified.digestStatus {
            throw try await failDigestMismatch(
                transferID: transferID, record: record, calculated: calculated, expected: expected,
                removeStaging: false, now: now
            )
        }
        let committedRelPath = "artifacts/\(verified.sha256).ipa"
        try TransferArtifactStorage.moveVerifiedFileToCommitted(
            stagedRelativePath: record.stagedFileRelativePath,
            committedRelativePath: committedRelPath, inside: rootDirectory
        )
        return try await finalizeCommit(
            transferID: transferID, expectedGeneration: record.generationToken,
            sha256: verified.sha256, byteCount: verified.byteCount,
            digestStatus: verified.digestStatus, committedRelPath: committedRelPath, now: now
        )?.artifact
    }

    public func readCommittedArtifactData(id artifactID: UUID) throws -> Data {
        guard let artifact = committedArtifacts[artifactID] else {
            throw VelaError.archiveUnsafe(stage: "artifact_read", summary: "Committed artifact not found.", code: "ARTIFACT_NOT_FOUND")
        }
        return try TransferArtifactStorage.readCommittedData(artifact: artifact, inside: rootDirectory)
    }

    public func exportCommittedArtifact(id artifactID: UUID, to destinationURL: URL) throws -> URL {
        guard let artifact = committedArtifacts[artifactID] else {
            throw VelaError.archiveUnsafe(stage: "artifact_export", summary: "Committed artifact not found.", code: "ARTIFACT_NOT_FOUND")
        }
        return try TransferArtifactStorage.exportCommittedData(artifact: artifact, inside: rootDirectory, to: destinationURL)
    }

    public func cleanupDisposableFile(at url: URL?, preservedPreviousGoodBackup: Bool = true) -> FileCleanupReport {
        AtomicFileStore.removeDisposableFile(at: url, preservedPreviousGoodFile: preservedPreviousGoodBackup)
    }

    public func transfer(id: UUID) -> TransferRecord? { transfers[id] }
    public func allTransfers() -> [TransferRecord] { transfers.values.sorted { $0.job.startedAt < $1.job.startedAt } }
    public func visibleActivityTransfers() -> [TransferRecord] { allTransfers().filter { !$0.isHiddenFromActivityTray && !$0.job.stage.isTerminal } }
    public func committedArtifact(id: UUID) -> CommittedArtifactRecord? { committedArtifacts[id] }
    public func allCommittedArtifacts() -> [CommittedArtifactRecord] { committedArtifacts.values.sorted { $0.committedAt < $1.committedAt } }

    func failDigestMismatch(
        transferID: UUID, record: TransferRecord, calculated: String, expected: String,
        removeStaging: Bool, now: Date
    ) async throws -> VelaError {
        let mismatchError = VelaError.archiveUnsafe(
            stage: "transfer_verify",
            summary: "Downloaded file digest (\(calculated.prefix(12))) did not match expected feed digest (\(expected.prefix(12))).",
            code: "TRANSFER_DIGEST_MISMATCH"
        )
        var failedRecord = record
        failedRecord.job = failedRecord.job.transitioning(to: .failed, error: mismatchError, at: now)
        failedRecord.hasServerResumeData = false
        failedRecord.resumableByteOffset = 0
        transfers[transferID] = failedRecord
        if removeStaging {
            _ = await journalStore.removeDisposableFile(
                at: failedRecord.stagingDirectoryRelativePath, preservedPreviousGoodFile: true
            )
        }
        try await persistJournal(at: now)
        return mismatchError
    }

    func finalizeCommit(
        transferID: UUID, expectedGeneration: UInt64, sha256: String, byteCount: Int64,
        digestStatus: DigestVerificationStatus, committedRelPath: String, now: Date
    ) async throws -> (record: TransferRecord, artifact: CommittedArtifactRecord)? {
        guard var latest = transfers[transferID],
              latest.job.stage != .cancelled, latest.job.stage != .completed,
              latest.generationToken == expectedGeneration else { return nil }
        let artifact = CommittedArtifactRecord(
            transferID: transferID, sha256Digest: sha256, committedRelativePath: committedRelPath,
            displayFilename: latest.provenance.suggestedDisplayName, byteCount: byteCount,
            provenance: latest.provenance, digestStatus: digestStatus, committedAt: now
        )
        committedArtifacts[artifact.id] = artifact
        latest.committedArtifactID = artifact.id
        latest.job.artifactDigest = sha256
        latest.hasServerResumeData = false
        latest.resumableByteOffset = 0
        latest.job = latest.job.transitioning(
            to: .completed, progress: .determinate(bytesCompleted: byteCount, totalBytes: byteCount), at: now
        )
        transfers[transferID] = latest
        _ = await journalStore.removeDisposableFile(
            at: latest.stagingDirectoryRelativePath, preservedPreviousGoodFile: true
        )
        try await persistJournal(at: now)
        return (latest, artifact)
    }

    func persistJournal(at timestamp: Date) async throws {
        let journal = TransferQueueJournal(
            transfers: Array(transfers.values),
            committedArtifacts: Array(committedArtifacts.values),
            savedAt: timestamp
        )
        try await journalStore.save(journal, to: journalRelativePath)
    }

    static func progressSnapshot(completedBytes: Int64, totalBytes: Int64?) -> JobProgressSnapshot {
        let safeCompleted = max(0, completedBytes)
        if let totalBytes, totalBytes > 0 {
            return .determinate(bytesCompleted: safeCompleted, totalBytes: totalBytes)
        }
        return .indeterminate(bytesCompleted: safeCompleted)
    }
}
