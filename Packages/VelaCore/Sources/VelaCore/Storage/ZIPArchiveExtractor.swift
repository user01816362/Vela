import Foundation

public extension ZIPArchiveReader {
    /// Streams an entry's uncompressed bytes in fixed-size chunks (O(1) RAM) and verifies CRC-32.
    func streamEntry(
        _ entry: ArchiveEntryMetadata,
        chunkSize: Int = 65_536,
        onChunk: (Data) throws -> Void
    ) throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: entry.localHeaderOffset)
        let hdr = SafeDataReader(data: try handle.read(upToCount: 30) ?? Data())
        guard hdr.count == 30,
              hdr.readUInt32LE(at: 0) == Self.localHeaderSignature,
              let nameLen = hdr.readUInt16LE(at: 26),
              let extraLen = hdr.readUInt16LE(at: 28) else {
            throw ZIPArchiveError.malformedLocalHeader(path: entry.path)
        }
        let (dataOffset, offOverflow) = entry.localHeaderOffset.addingReportingOverflow(
            30 + UInt64(nameLen) + UInt64(extraLen)
        )
        guard !offOverflow else {
            throw ZIPArchiveError.malformedLocalHeader(path: entry.path)
        }
        try handle.seek(toOffset: dataOffset)

        let safeChunk = max(4096, chunkSize)
        var crc = StreamingCRC32()
        var decoded: UInt64 = 0

        switch entry.compressionMethod {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else {
                throw ZIPArchiveError.sizeMismatch(path: entry.path, expected: entry.uncompressedSize, actual: entry.compressedSize)
            }
            var remaining = entry.compressedSize
            while remaining > 0 {
                let toRead = Int(min(UInt64(safeChunk), remaining))
                guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                    throw ZIPArchiveError.truncatedData(path: entry.path)
                }
                crc.update(chunk)
                decoded += UInt64(chunk.count)
                remaining -= UInt64(chunk.count)
                try onChunk(chunk)
            }
        case 8:
            if entry.compressedSize > 0 || entry.uncompressedSize > 0 {
                decoded = try ZIPRawDeflateCodec.decodeStream(
                    from: handle,
                    compressedSize: entry.compressedSize,
                    path: entry.path,
                    chunkSize: safeChunk,
                    crc: &crc,
                    onChunk: onChunk
                )
            }
        default:
            throw ZIPArchiveError.unsupportedCompressionMethod(path: entry.path, method: entry.compressionMethod)
        }

        guard decoded == entry.uncompressedSize else {
            throw ZIPArchiveError.sizeMismatch(path: entry.path, expected: entry.uncompressedSize, actual: decoded)
        }
        let actualCRC = crc.finalize()
        guard actualCRC == entry.crc32 else {
            throw ZIPArchiveError.crcMismatch(path: entry.path, expected: entry.crc32, actual: actualCRC)
        }
    }
}

public extension ArchiveValidationPolicy {
    static let `default` = ArchiveValidationPolicy()
}

public struct ZIPExtractionSummary: Sendable, Equatable {
    public let extractedFileCount: Int
    public let extractedSymlinkCount: Int
    public let totalUncompressedBytes: UInt64

    public init(extractedFileCount: Int, extractedSymlinkCount: Int, totalUncompressedBytes: UInt64) {
        self.extractedFileCount = extractedFileCount
        self.extractedSymlinkCount = extractedSymlinkCount
        self.totalUncompressedBytes = totalUncompressedBytes
    }
}

/// Hardened streaming ZIP/ZIP64 extractor enforcing SafePath boundaries, symlink
/// containment, live decoded zip-bomb limits, CRC-32 integrity, and POSIX permissions.
public struct ZIPArchiveExtractor: Sendable {
    private static let streamChunkSize = 65_536

    public init() {}

    public func extract(
        archiveURL: URL,
        to destinationDirectory: URL,
        policy: ArchiveValidationPolicy = .default
    ) throws -> ZIPExtractionSummary {
        let reader = try ZIPArchiveReader(fileURL: archiveURL, maxEntryCount: policy.maxEntryCount)
        let fileManager = FileManager.default
        let destinationExisted = fileManager.fileExists(atPath: destinationDirectory.path)
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        var createdPaths: [URL] = []
        var extractedFileCount = 0
        var extractedSymlinkCount = 0
        var totalActualBytes: UInt64 = 0
        var cumulativeCompressedBytes: UInt64 = 0

        do {
            for entry in reader.entries {
                guard entry.uncompressedSize <= UInt64(policy.maxSingleEntryBytes) else {
                    throw Self.unsafe("An archive entry exceeds the maximum permitted size.", "ZIP_ENTRY_TOO_LARGE")
                }
                let (compSum, compOverflow) = cumulativeCompressedBytes.addingReportingOverflow(entry.compressedSize)
                cumulativeCompressedBytes = compOverflow ? UInt64.max : compSum

                let leafURL = try Self.prepareSafeLeafURL(
                    for: entry.path,
                    inside: destinationDirectory,
                    fileManager: fileManager
                )

                if entry.isDirectory {
                    try Self.removeIfNonDirectoryExists(at: leafURL, fileManager: fileManager)
                    try fileManager.createDirectory(at: leafURL, withIntermediateDirectories: true)
                    continue
                }

                if entry.isSymlink {
                    var linkData = Data()
                    var entryActual: UInt64 = 0
                    try reader.streamEntry(entry, chunkSize: 4096) { chunk in
                        entryActual += UInt64(chunk.count)
                        totalActualBytes += UInt64(chunk.count)
                        guard entryActual <= UInt64(SafePath.maxPathUTF8Bytes) else {
                            throw Self.unsafe("Archive symbolic link target exceeds maximum length.", "ZIP_SYMLINK_TOO_LONG")
                        }
                        try Self.enforceLimits(
                            entryActual: entryActual, entryCompressed: entry.compressedSize,
                            totalActual: totalActualBytes, totalCompressed: cumulativeCompressedBytes, policy: policy
                        )
                        linkData.append(chunk)
                    }
                    guard let linkTarget = String(data: linkData, encoding: .utf8), !linkTarget.isEmpty else {
                        throw Self.unsafe("Archive contains an unreadable symbolic link.", "ZIP_SYMLINK_UNREADABLE")
                    }
                    try SafePath.validateArchiveSymlink(entryPath: entry.path, linkTarget: linkTarget)
                    try Self.removeIfItemExists(at: leafURL, fileManager: fileManager)
                    try fileManager.createSymbolicLink(atPath: leafURL.path, withDestinationPath: linkTarget)
                    createdPaths.append(leafURL)
                    extractedSymlinkCount += 1
                    continue
                }

                try Self.removeIfItemExists(at: leafURL, fileManager: fileManager)
                guard fileManager.createFile(atPath: leafURL.path, contents: nil) else {
                    throw ZIPArchiveError.writeFailed("Could not create extracted file '\(entry.path)'.")
                }
                createdPaths.append(leafURL)

                var entryActual: UInt64 = 0
                let outHandle = try FileHandle(forWritingTo: leafURL)
                var handleClosed = false
                defer { if !handleClosed { try? outHandle.close() } }

                try reader.streamEntry(entry, chunkSize: Self.streamChunkSize) { chunk in
                    entryActual += UInt64(chunk.count)
                    totalActualBytes += UInt64(chunk.count)
                    try Self.enforceLimits(
                        entryActual: entryActual, entryCompressed: entry.compressedSize,
                        totalActual: totalActualBytes, totalCompressed: cumulativeCompressedBytes, policy: policy
                    )
                    try outHandle.write(contentsOf: chunk)
                }
                try outHandle.close()
                handleClosed = true

                let posixPerms = entry.unixMode & 0o777
                if posixPerms != 0 {
                    try fileManager.setAttributes([.posixPermissions: NSNumber(value: posixPerms)], ofItemAtPath: leafURL.path)
                }
                extractedFileCount += 1
            }

            return ZIPExtractionSummary(
                extractedFileCount: extractedFileCount,
                extractedSymlinkCount: extractedSymlinkCount,
                totalUncompressedBytes: totalActualBytes
            )
        } catch {
            if !destinationExisted {
                try? fileManager.removeItem(at: destinationDirectory)
            } else {
                for url in createdPaths.reversed() {
                    try? fileManager.removeItem(at: url)
                }
            }
            throw error
        }
    }

    private static func prepareSafeLeafURL(
        for relativePath: String,
        inside rootDirectory: URL,
        fileManager: FileManager
    ) throws -> URL {
        let safeTarget = try SafePath.resolve(relativePath: relativePath, inside: rootDirectory, allowNonexistentLeaf: true)
        let components = try SafePath.validatedRelativeComponents(from: relativePath)
        guard components.count > 1 else {
            return safeTarget.rootURL.appendingPathComponent(components[0], isDirectory: false)
        }
        let parentRelative = components.dropLast().joined(separator: "/")
        let safeParent = try SafePath.resolve(relativePath: parentRelative, inside: rootDirectory, allowNonexistentLeaf: true)
        try fileManager.createDirectory(at: safeParent.resolvedURL, withIntermediateDirectories: true)
        let verifiedParent = try SafePath.resolve(relativePath: parentRelative, inside: rootDirectory, allowNonexistentLeaf: false)
        return verifiedParent.resolvedURL.appendingPathComponent(components[components.count - 1], isDirectory: false)
    }

    private static func removeIfItemExists(at url: URL, fileManager: FileManager) throws {
        if (try? fileManager.attributesOfItem(atPath: url.path)) != nil {
            try fileManager.removeItem(at: url)
        }
    }

    private static func removeIfNonDirectoryExists(at url: URL, fileManager: FileManager) throws {
        if let attrs = try? fileManager.attributesOfItem(atPath: url.path),
           (attrs[.type] as? FileAttributeType) != .typeDirectory {
            try fileManager.removeItem(at: url)
        }
    }

    private static func enforceLimits(
        entryActual: UInt64,
        entryCompressed: UInt64,
        totalActual: UInt64,
        totalCompressed: UInt64,
        policy: ArchiveValidationPolicy
    ) throws {
        guard entryActual <= UInt64(policy.maxSingleEntryBytes) else {
            throw unsafe("Archive entry decoded size exceeds the maximum permitted size.", "ZIP_ENTRY_TOO_LARGE")
        }
        guard totalActual <= UInt64(policy.maxUncompressedTotalBytes) else {
            throw unsafe("Archive decoded size exceeds the safety limit.", "ZIP_TOTAL_SIZE_EXCEEDED")
        }
        let threshold = UInt64(policy.compressionRatioThresholdBytes)
        if entryActual >= threshold {
            let ratio = Double(entryActual) / max(Double(entryCompressed), 1.0)
            if ratio > policy.maxCompressionRatio {
                throw unsafe("Archive entry triggered zip-bomb protection (ratio \(Int(ratio))x).", "ZIP_BOMB_RATIO")
            }
        }
        if totalActual >= threshold {
            let ratio = Double(totalActual) / max(Double(totalCompressed), 1.0)
            if ratio > policy.maxCompressionRatio {
                throw unsafe("Archive cumulative expansion triggered zip-bomb protection (ratio \(Int(ratio))x).", "ZIP_BOMB_CUMULATIVE_RATIO")
            }
        }
    }

    private static func unsafe(_ summary: String, _ code: String) -> VelaError {
        VelaError.archiveUnsafe(stage: "archive_extraction", summary: summary, code: code)
    }
}
