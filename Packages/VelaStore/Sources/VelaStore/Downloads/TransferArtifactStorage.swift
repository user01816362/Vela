import CryptoKit
import Foundation
import VelaCore

/// Handles isolated staging file I/O, SHA-256 verification, digest-addressed artifact reads,
/// and non-crashing disposable cleanup for `TransferQueueEngine`.
enum TransferArtifactStorage: Sendable {
    static func createStagingDirectory(relativePath: String, inside rootDirectory: URL) throws -> SafePath {
        let stagingSafe = try SafePath.resolve(relativePath: relativePath, inside: rootDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: stagingSafe.resolvedURL, withIntermediateDirectories: true)
        return stagingSafe
    }

    static func writeStagedPayload(_ data: Data, relativePath: String, inside rootDirectory: URL) throws {
        let filePath = try SafePath.resolve(relativePath: relativePath, inside: rootDirectory)
        let fm = FileManager.default
        try fm.createDirectory(
            at: filePath.resolvedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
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
            calculatedSHA256: sha256,
            feedDeclaredSHA256: expectedSHA256
        )
        return (stagedData, sha256, digestStatus)
    }

    static func readCommittedData(
        artifact: CommittedArtifactRecord,
        inside rootDirectory: URL
    ) throws -> Data {
        let safePath = try SafePath.resolve(relativePath: artifact.committedRelativePath, inside: rootDirectory)
        return try Data(contentsOf: safePath.resolvedURL)
    }

    static func exportCommittedData(
        artifact: CommittedArtifactRecord,
        inside rootDirectory: URL,
        to destinationURL: URL
    ) throws -> URL {
        let data = try readCommittedData(artifact: artifact, inside: rootDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destinationURL, options: [.atomic])
        return destinationURL
    }
}
