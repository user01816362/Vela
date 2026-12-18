import Foundation
import VelaCore

/// Transfer queue actor providing per-transfer isolated staging directories (P2),
/// Hide vs Cancel & non-cancellable handoff semantics (P3), session-local task identity
/// and generation guards (P4), redirect & digest enforcement (P5), and crash-safe
/// atomic journaling with tolerant disposable cleanup (P8).
public actor TransferQueueEngine {
    public nonisolated let rootDirectory: URL
    public nonisolated let sessionID: UUID

    private let journalStore: AtomicFileStore
    private let journalRelativePath: String
    private var transfers: [UUID: TransferRecord] = [:]
    private var committedArtifacts: [UUID: CommittedArtifactRecord] = [:]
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

    /// Loads any persisted queue journal after app relaunch.
    @discardableResult
    public func restoreJournal() async throws -> TransferQueueJournal? {
        let loaded = try await journalStore.load(TransferQueueJournal.self, from: journalRelativePath)
        guard let journal = loaded.value else { return nil }
        for record in journal.transfers {
            transfers[record.id] = record
            if record.generationToken > generationCounter {
                generationCounter = record.generationToken
            }
        }
        for artifact in journal.committedArtifacts {
            committedArtifacts[artifact.id] = artifact
        }
        return journal
    }

    /// Enqueues a new HTTPS download into its own unique private staging directory (`staging/<UUID>/`),
    /// ensuring two simultaneous `Reader.ipa` transfers from different servers never collide (P2).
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

        let progress: JobProgressSnapshot = if let expectedTotalBytes, expectedTotalBytes > 0 {
            .determinate(bytesCompleted: 0, totalBytes: expectedTotalBytes)
        } else {
            .indeterminate(bytesCompleted: 0)
        }

        let job = JobRecord(
            id: transferID,
            bundleIdentifier: bundleIdentifier,
            appName: appName,
            outcome: outcome,
            stage: .queued,
            accountID: accountID,
            teamID: teamID,
            progress: progress,
            isCancellable: true,
            startedAt: now,
            updatedAt: now
        )
        let provenance = TransferProvenance(
            accountID: accountID,
            sourceID: sourceID,
            sourceDomain: validated.host,
            originalURL: validated.url,
            expectedSHA256: expectedSHA256,
            suggestedDisplayName: suggestedFilename
        )
        let record = TransferRecord(
            id: transferID,
            sessionID: sessionID,
            sessionTaskID: taskID,
            generationToken: generationCounter,
            stagingDirectoryRelativePath: stagingDirRel,
            stagedFileRelativePath: stagedFileRel,
            job: job,
            provenance: provenance
        )

        transfers[transferID] = record
        try await persistJournal(at: now)
        return record
    }

    /// Writes received bytes to the transfer's private staging directory.
    /// Ignores stale callbacks from cancelled jobs or older sessions/generations (P3, P4).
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
            data,
            relativePath: record.stagedFileRelativePath,
            inside: rootDirectory
        )

        let resolvedTotal = totalBytes ?? record.job.progress.totalBytes
        let progress: JobProgressSnapshot = if let resolvedTotal, resolvedTotal > 0 {
            .determinate(bytesCompleted: Int64(data.count), totalBytes: resolvedTotal)
        } else {
            .indeterminate(bytesCompleted: Int64(data.count))
        }

        record.job = record.job.transitioning(to: .downloading, progress: progress, at: now)
        transfers[transferID] = record
        try await persistJournal(at: now)
        return record
    }

    /// Evaluates an HTTP redirect for a transfer, disallowing untrusted hosts and stripping credentials on origin change (P5).
    public func evaluateRedirect(
        for transferID: UUID,
        to destinationURL: URL,
        approvedHosts: Set<String>? = nil
    ) -> RedirectDecision? {
        guard let record = transfers[transferID] else { return nil }
        return SourceTrustEvaluator.validateDownloadRedirect(
            from: record.provenance.originalURL,
            to: destinationURL,
            approvedHosts: approvedHosts
        )
    }

    /// Collapses the Activity row without cancelling or stopping the underlying job (P3: Hide != Cancel).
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

    /// Transitions a transfer's job stage. Once `.checkingInstallation` begins, `isCancellable` becomes `false`.
    /// Late updates to an already cancelled transfer are ignored cleanly (P3).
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

    /// Cancels a cancellable transfer and cleans up ONLY its isolated private staging folder (P2, P3, P8).
    /// Refuses cancellation once `.checkingInstallation` has started.
    public func cancelTransfer(_ transferID: UUID, now: Date = Date()) async throws -> TransferCancelOutcome {
        guard var record = transfers[transferID] else {
            return .notFound(transferID: transferID)
        }
        guard record.job.isCancellable, record.job.stage.allowsCancellation else {
            return .notCancellable(
                transferID: transferID,
                stage: record.job.stage,
                reason: "This transfer has reached \(record.job.stage.rawValue) and can no longer be safely cancelled."
            )
        }

        record.job = record.job.transitioning(to: .cancelled, at: now)
        record.hasServerResumeData = false
        record.resumableByteOffset = 0
        transfers[transferID] = record

        let cleanupReport = await journalStore.removeDisposableFile(
            at: record.stagingDirectoryRelativePath,
            preservedPreviousGoodFile: true
        )
        try await persistJournal(at: now)
        return .cancelled(transferID: transferID, cleanupReport: cleanupReport)
    }

    /// Pauses an active transfer and records whether server resume data is available.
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

    /// Resolves explicit `Resume`, `Restart download · 86 MB`, `Restart · size unknown`, or mobile-data block (P2).
    public func resolveResumeAction(
        for transferID: UUID,
        mobileDataPolicy: MobileDataPolicy,
        networkPath: NetworkPathKind
    ) -> TransferResumeAction? {
        transfers[transferID]?.resumeAction(mobileDataPolicy: mobileDataPolicy, networkPath: networkPath)
    }

    /// Verifies SHA-256 digest of the staged payload and commits by verified digest while
    /// preserving per-account and per-source provenance even for identical bytes (P2, P5).
    /// Returns `nil` cleanly on late completion after cancellation or session mismatch (P3, P4).
    public func commitStagedTransfer(
        _ transferID: UUID,
        sessionID incomingSessionID: UUID? = nil,
        generationToken incomingGeneration: UInt64? = nil,
        now: Date = Date()
    ) async throws -> CommittedArtifactRecord? {
        guard var record = transfers[transferID] else { return nil }
        if record.job.stage == .cancelled || record.job.stage == .completed { return nil }
        if let incomingSessionID, incomingSessionID != record.sessionID { return nil }
        if let incomingGeneration, incomingGeneration != record.generationToken { return nil }

        let verified = try TransferArtifactStorage.verifyAndReadStagedPayload(
            relativePath: record.stagedFileRelativePath,
            inside: rootDirectory,
            expectedSHA256: record.provenance.expectedSHA256
        )

        if case .mismatch(let calculated, let expected) = verified.digestStatus {
            let mismatchError = VelaError.archiveUnsafe(
                stage: "transfer_verify",
                summary: "Downloaded file digest (\(calculated.prefix(12))) did not match expected feed digest (\(expected.prefix(12))).",
                code: "TRANSFER_DIGEST_MISMATCH"
            )
            record.job = record.job.transitioning(to: .failed, error: mismatchError, at: now)
            transfers[transferID] = record
            try await persistJournal(at: now)
            throw mismatchError
        }

        let committedRelPath = "artifacts/\(verified.sha256).ipa"
        try await journalStore.saveRawData(verified.data, to: committedRelPath)

        guard var latest = transfers[transferID],
              latest.job.stage != .cancelled, latest.job.stage != .completed,
              latest.generationToken == record.generationToken else { return nil }

        let artifact = CommittedArtifactRecord(
            transferID: transferID,
            sha256Digest: verified.sha256,
            committedRelativePath: committedRelPath,
            displayFilename: latest.provenance.suggestedDisplayName,
            byteCount: Int64(verified.data.count),
            provenance: latest.provenance,
            digestStatus: verified.digestStatus,
            committedAt: now
        )
        committedArtifacts[artifact.id] = artifact
        latest.committedArtifactID = artifact.id
        latest.job.artifactDigest = verified.sha256
        latest.job = latest.job.transitioning(
            to: .completed,
            progress: .determinate(bytesCompleted: Int64(verified.data.count), totalBytes: Int64(verified.data.count)),
            at: now
        )
        transfers[transferID] = latest

        _ = await journalStore.removeDisposableFile(
            at: latest.stagingDirectoryRelativePath,
            preservedPreviousGoodFile: true
        )
        try await persistJournal(at: now)
        return artifact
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

    /// Cleans up a disposable export/temp file without trapping when already missing (P8).
    public func cleanupDisposableFile(at url: URL?, preservedPreviousGoodBackup: Bool = true) -> FileCleanupReport {
        AtomicFileStore.removeDisposableFile(at: url, preservedPreviousGoodFile: preservedPreviousGoodBackup)
    }

    public func transfer(id: UUID) -> TransferRecord? { transfers[id] }
    public func allTransfers() -> [TransferRecord] { transfers.values.sorted { $0.job.startedAt < $1.job.startedAt } }
    public func visibleActivityTransfers() -> [TransferRecord] { allTransfers().filter { !$0.isHiddenFromActivityTray && !$0.job.stage.isTerminal } }
    public func committedArtifact(id: UUID) -> CommittedArtifactRecord? { committedArtifacts[id] }
    public func allCommittedArtifacts() -> [CommittedArtifactRecord] { committedArtifacts.values.sorted { $0.committedAt < $1.committedAt } }

    private func persistJournal(at timestamp: Date) async throws {
        let journal = TransferQueueJournal(
            transfers: Array(transfers.values),
            committedArtifacts: Array(committedArtifacts.values),
            savedAt: timestamp
        )
        try await journalStore.save(journal, to: journalRelativePath)
    }
}
