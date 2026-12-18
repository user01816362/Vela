import Foundation
import VelaCore

public enum MobileDataPolicy: String, Sendable, Codable, Hashable, CaseIterable {
    case wifiOnly
    case allowCellular
    case askOverCellular
}

public enum NetworkPathKind: String, Sendable, Codable, Hashable, CaseIterable {
    case wifi
    case cellular
    case offline
}

public enum TransferSizeFormatter: Sendable {
    /// Deterministic decimal file-size formatting aligned with iOS `.file` byte counts
    /// (e.g. `86_000_000` -> `"86 MB"`).
    public static func formatByteCount(_ bytes: Int64) -> String {
        let safe = max(0, bytes)
        let gigabyte: Int64 = 1_000_000_000
        let megabyte: Int64 = 1_000_000
        let kilobyte: Int64 = 1_000

        if safe >= gigabyte {
            let gb = Double(safe) / Double(gigabyte)
            if abs(gb.rounded() - gb) < 0.05 {
                return "\(Int(gb.rounded())) GB"
            }
            return String(format: "%.1f GB", locale: Locale(identifier: "en_US_POSIX"), gb)
        }
        if safe >= megabyte {
            let mb = Int((Double(safe) / Double(megabyte)).rounded())
            return "\(max(1, mb)) MB"
        }
        if safe >= kilobyte {
            let kb = Int((Double(safe) / Double(kilobyte)).rounded())
            return "\(max(1, kb)) KB"
        }
        return "\(safe) B"
    }
}

public enum TransferResumeAction: Sendable, Codable, Hashable {
    case resume(resumableBytes: Int64, totalBytes: Int64?)
    case restart(totalBytes: Int64?, requiresCellularRecheck: Bool)
    case blockedByMobileDataPolicy(reason: String)

    /// Explicit user-facing action title distinguishing true server resumption
    /// from full restarts with known or unknown size (P2).
    public var buttonTitle: String {
        switch self {
        case .resume:
            return "Resume"
        case .restart(let totalBytes, _):
            if let totalBytes, totalBytes > 0 {
                return "Restart download · \(TransferSizeFormatter.formatByteCount(totalBytes))"
            }
            return "Restart · size unknown"
        case .blockedByMobileDataPolicy:
            return "Waiting for Wi-Fi"
        }
    }
}

public struct TransferProvenance: Sendable, Codable, Hashable {
    public let accountID: String?
    public let sourceID: String?
    public let sourceDomain: String?
    public let originalURL: URL
    public let expectedSHA256: String?
    public let suggestedDisplayName: String

    public init(
        accountID: String? = nil,
        sourceID: String? = nil,
        sourceDomain: String? = nil,
        originalURL: URL,
        expectedSHA256: String? = nil,
        suggestedDisplayName: String
    ) {
        self.accountID = accountID
        self.sourceID = sourceID
        self.sourceDomain = sourceDomain?.lowercased()
        self.originalURL = originalURL
        self.expectedSHA256 = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.suggestedDisplayName = SafePath.sanitizeDisplayFilename(suggestedDisplayName, fallback: "Package.ipa")
    }
}

public struct CommittedArtifactRecord: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public let transferID: UUID
    public let sha256Digest: String
    public let committedRelativePath: String
    public let displayFilename: String
    public let byteCount: Int64
    public let provenance: TransferProvenance
    public let digestStatus: DigestVerificationStatus
    public let committedAt: Date

    public init(
        id: UUID = UUID(),
        transferID: UUID,
        sha256Digest: String,
        committedRelativePath: String,
        displayFilename: String,
        byteCount: Int64,
        provenance: TransferProvenance,
        digestStatus: DigestVerificationStatus,
        committedAt: Date = Date()
    ) {
        self.id = id
        self.transferID = transferID
        self.sha256Digest = sha256Digest.lowercased()
        self.committedRelativePath = committedRelativePath
        self.displayFilename = displayFilename
        self.byteCount = byteCount
        self.provenance = provenance
        self.digestStatus = digestStatus
        self.committedAt = committedAt
    }
}

public struct TransferRecord: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public let sessionID: UUID
    public let sessionTaskID: Int
    public let generationToken: UInt64
    public let stagingDirectoryRelativePath: String
    public let stagedFileRelativePath: String
    public var job: JobRecord
    public var provenance: TransferProvenance
    public var isHiddenFromActivityTray: Bool
    public var hasServerResumeData: Bool
    public var resumableByteOffset: Int64
    public var committedArtifactID: UUID?

    public init(
        id: UUID,
        sessionID: UUID,
        sessionTaskID: Int,
        generationToken: UInt64,
        stagingDirectoryRelativePath: String,
        stagedFileRelativePath: String,
        job: JobRecord,
        provenance: TransferProvenance,
        isHiddenFromActivityTray: Bool = false,
        hasServerResumeData: Bool = false,
        resumableByteOffset: Int64 = 0,
        committedArtifactID: UUID? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.sessionTaskID = sessionTaskID
        self.generationToken = generationToken
        self.stagingDirectoryRelativePath = stagingDirectoryRelativePath
        self.stagedFileRelativePath = stagedFileRelativePath
        self.job = job
        self.provenance = provenance
        self.isHiddenFromActivityTray = isHiddenFromActivityTray
        self.hasServerResumeData = hasServerResumeData
        self.resumableByteOffset = max(0, resumableByteOffset)
        self.committedArtifactID = committedArtifactID
    }

    public func resumeAction(
        mobileDataPolicy: MobileDataPolicy,
        networkPath: NetworkPathKind
    ) -> TransferResumeAction {
        if networkPath == .offline {
            return .blockedByMobileDataPolicy(reason: "Device is offline.")
        }
        if networkPath == .cellular && mobileDataPolicy == .wifiOnly {
            return .blockedByMobileDataPolicy(
                reason: "Cellular downloads are disabled in your mobile-data settings."
            )
        }
        if hasServerResumeData && resumableByteOffset > 0 {
            return .resume(
                resumableBytes: resumableByteOffset,
                totalBytes: job.progress.totalBytes
            )
        }
        return .restart(
            totalBytes: job.progress.totalBytes,
            requiresCellularRecheck: networkPath == .cellular && mobileDataPolicy == .askOverCellular
        )
    }
}

public enum TransferCancelOutcome: Sendable, Codable, Hashable {
    case cancelled(transferID: UUID, cleanupReport: FileCleanupReport)
    case notCancellable(transferID: UUID, stage: JobStage, reason: String)
    case notFound(transferID: UUID)
}

public struct TransferQueueJournal: Sendable, Codable, Hashable {
    public var transfers: [TransferRecord]
    public var committedArtifacts: [CommittedArtifactRecord]
    public var savedAt: Date

    public init(
        transfers: [TransferRecord],
        committedArtifacts: [CommittedArtifactRecord],
        savedAt: Date = Date()
    ) {
        self.transfers = transfers
        self.committedArtifacts = committedArtifacts
        self.savedAt = savedAt
    }
}
