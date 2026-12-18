import Compression
import Foundation

public struct ArchiveEntryMetadata: Sendable, Codable, Hashable {
    public let path: String
    public let compressionMethod: UInt16
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    public let localHeaderOffset: UInt64
    public let isSymlink: Bool
    public let isDirectory: Bool
    public let unixMode: UInt16
    public let crc32: UInt32

    public init(
        path: String,
        compressionMethod: UInt16,
        compressedSize: UInt64,
        uncompressedSize: UInt64,
        localHeaderOffset: UInt64,
        isSymlink: Bool,
        isDirectory: Bool,
        unixMode: UInt16 = 0,
        crc32: UInt32 = 0
    ) {
        self.path = path
        self.compressionMethod = compressionMethod
        self.compressedSize = compressedSize
        self.uncompressedSize = uncompressedSize
        self.localHeaderOffset = localHeaderOffset
        self.isSymlink = isSymlink
        self.isDirectory = isDirectory
        self.unixMode = unixMode
        self.crc32 = crc32
    }
}

/// Bounds-checked pure-Swift ZIP/ZIP64 reader supporting O(1)-RAM file streaming
/// and in-memory inspection (Stored + RFC 1951 raw Deflate).
public struct ZIPArchiveReader: Sendable {
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let zip64LocatorSignature: UInt32 = 0x07064b50
    private static let zip64EOCDSignature: UInt32 = 0x06064b50
    private static let centralDirSignature: UInt32 = 0x02014b50
    internal static let localHeaderSignature: UInt32 = 0x04034b50
    private static let zip64ExtraHeaderID: UInt16 = 0x0001
    private static let zip64Sentinel32: UInt32 = 0xFFFF_FFFF
    private static let unixSymlinkMode: UInt16 = 0o120000
    private static let unixFileTypeMask: UInt16 = 0o170000

    public let fileURL: URL
    public let entries: [ArchiveEntryMetadata]

    public init(fileURL: URL, maxEntryCount: Int = 20_000) throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else {
            throw Self.fail("File is too small to be a valid ZIP/IPA archive.", "ZIP_TOO_SMALL")
        }

        let tailLen = min(fileSize, 65_557)
        let tailStart = fileSize - tailLen
        try handle.seek(toOffset: tailStart)
        let tailReader = SafeDataReader(data: try Self.readExact(from: handle, count: Int(tailLen)))
        let eocdRel = try Self.locateEOCD(in: tailReader)
        let eocdFileOffset = tailStart + UInt64(eocdRel)

        var entryCount = UInt64(tailReader.readUInt16LE(at: eocdRel + 10) ?? 0)
        var cdSize = UInt64(tailReader.readUInt32LE(at: eocdRel + 12) ?? 0)
        var cdOffset = UInt64(tailReader.readUInt32LE(at: eocdRel + 16) ?? 0)

        if eocdFileOffset >= 20 {
            try handle.seek(toOffset: eocdFileOffset - 20)
            let loc = SafeDataReader(data: try Self.readExact(from: handle, count: 20))
            if loc.readUInt32LE(at: 0) == Self.zip64LocatorSignature,
               let z64Off = loc.readUInt64LE(at: 8) {
                let (z64End, z64Overflow) = z64Off.addingReportingOverflow(56)
                if !z64Overflow, z64End <= fileSize {
                    try handle.seek(toOffset: z64Off)
                    let z64 = SafeDataReader(data: try Self.readExact(from: handle, count: 56))
                    if z64.readUInt32LE(at: 0) == Self.zip64EOCDSignature {
                        entryCount = z64.readUInt64LE(at: 32) ?? entryCount
                        cdSize = z64.readUInt64LE(at: 40) ?? cdSize
                        cdOffset = z64.readUInt64LE(at: 48) ?? cdOffset
                    }
                }
            }
        }

        guard entryCount <= UInt64(max(0, maxEntryCount)) else {
            throw Self.fail("Archive entry count exceeds safety limit.", "ZIP_ENTRY_COUNT_EXCEEDED")
        }
        guard cdSize <= UInt64(Int.max) else {
            throw Self.fail("Central directory bounds overflow.", "ZIP_CD_OVERFLOW")
        }
        let (cdEnd, cdOverflow) = cdOffset.addingReportingOverflow(cdSize)
        guard !cdOverflow, cdEnd <= fileSize else {
            throw Self.fail("Central directory extends past end of file.", "ZIP_CD_OUT_OF_BOUNDS")
        }

        try handle.seek(toOffset: cdOffset)
        let cdData = try Self.readExact(from: handle, count: Int(cdSize))
        self.fileURL = fileURL
        self.entries = try Self.parseCentralDirectoryEntries(
            in: SafeDataReader(data: cdData),
            start: 0,
            end: cdData.count,
            entryCount: Int(entryCount)
        )
    }

    public static func parseCentralDirectory(
        in reader: SafeDataReader,
        maxEntryCount: Int
    ) throws -> [ArchiveEntryMetadata] {
        guard reader.count >= 22 else {
            throw fail("File is too small to be a valid ZIP/IPA archive.", "ZIP_TOO_SMALL")
        }
        let eocdOffset = try locateEOCD(in: reader)
        var entryCount = UInt64(reader.readUInt16LE(at: eocdOffset + 10) ?? 0)
        var cdSize = UInt64(reader.readUInt32LE(at: eocdOffset + 12) ?? 0)
        var cdOffset = UInt64(reader.readUInt32LE(at: eocdOffset + 16) ?? 0)

        if eocdOffset >= 20, reader.readUInt32LE(at: eocdOffset - 20) == zip64LocatorSignature,
           let z64Offset = reader.readUInt64LE(at: eocdOffset - 12),
           z64Offset <= UInt64(Int.max),
           reader.readUInt32LE(at: Int(z64Offset)) == zip64EOCDSignature {
            let z = Int(z64Offset)
            entryCount = reader.readUInt64LE(at: z + 32) ?? entryCount
            cdSize = reader.readUInt64LE(at: z + 40) ?? cdSize
            cdOffset = reader.readUInt64LE(at: z + 48) ?? cdOffset
        }

        guard entryCount <= UInt64(max(0, maxEntryCount)) else {
            throw fail("Archive entry count exceeds safety limit.", "ZIP_ENTRY_COUNT_EXCEEDED")
        }
        guard cdOffset <= UInt64(Int.max), cdSize <= UInt64(Int.max) else {
            throw fail("Central directory bounds overflow.", "ZIP_CD_OVERFLOW")
        }
        let (cdEnd, cdEndOverflow) = Int(cdOffset).addingReportingOverflow(Int(cdSize))
        guard !cdEndOverflow, cdEnd <= reader.count else {
            throw fail("Central directory extends past end of file.", "ZIP_CD_OUT_OF_BOUNDS")
        }
        return try parseCentralDirectoryEntries(in: reader, start: Int(cdOffset), end: cdEnd, entryCount: Int(entryCount))
    }

    private static func locateEOCD(in reader: SafeDataReader) throws -> Int {
        let maxSearchStart = max(0, reader.count - 65_557)
        for offset in stride(from: reader.count - 22, through: maxSearchStart, by: -1) {
            if reader.readUInt32LE(at: offset) == eocdSignature,
               let commentLen = reader.readUInt16LE(at: offset + 20) {
                let (endPos, overflow) = offset.addingReportingOverflow(22 + Int(commentLen))
                if !overflow, endPos == reader.count { return offset }
            }
        }
        throw fail("ZIP End of Central Directory record not found.", "ZIP_EOCD_NOT_FOUND")
    }

    private static func parseCentralDirectoryEntries(
        in reader: SafeDataReader,
        start: Int,
        end cdEnd: Int,
        entryCount: Int
    ) throws -> [ArchiveEntryMetadata] {
        var entries: [ArchiveEntryMetadata] = []
        entries.reserveCapacity(entryCount)
        var cursor = start

        for _ in 0..<entryCount {
            let (headerEnd, hdrOverflow) = cursor.addingReportingOverflow(46)
            guard !hdrOverflow, headerEnd <= cdEnd,
                  reader.readUInt32LE(at: cursor) == centralDirSignature,
                  let method = reader.readUInt16LE(at: cursor + 10),
                  let crc32 = reader.readUInt32LE(at: cursor + 16),
                  let comp32 = reader.readUInt32LE(at: cursor + 20),
                  let uncomp32 = reader.readUInt32LE(at: cursor + 24),
                  let nameLen = reader.readUInt16LE(at: cursor + 28),
                  let extraLen = reader.readUInt16LE(at: cursor + 30),
                  let commentLen = reader.readUInt16LE(at: cursor + 32),
                  let extAttrs = reader.readUInt32LE(at: cursor + 38),
                  let localOff32 = reader.readUInt32LE(at: cursor + 42) else {
                throw fail("Central directory entry is malformed.", "ZIP_CD_MALFORMED")
            }

            let variableLen = Int(nameLen) + Int(extraLen) + Int(commentLen)
            let (extraStart, extraOverflow) = headerEnd.addingReportingOverflow(Int(nameLen))
            let (nextCursor, nextOverflow) = headerEnd.addingReportingOverflow(variableLen)
            guard !extraOverflow, !nextOverflow, extraStart <= nextCursor, nextCursor <= cdEnd,
                  let rawName = reader.readUTF8String(at: headerEnd, length: Int(nameLen)) else {
                throw fail("Archive entry path is unreadable.", "ZIP_ENTRY_PATH_UNREADABLE")
            }

            let resolved = try resolveZIP64EntryFields(
                in: reader, extraStart: extraStart, extraLength: Int(extraLen),
                compressedSize32: comp32, uncompressedSize32: uncomp32, localHeaderOffset32: localOff32
            )
            let normalizedPath = try SafePath.validatedRelativeComponents(from: rawName).joined(separator: "/")
            let unixMode = UInt16(truncatingIfNeeded: extAttrs >> 16)
            entries.append(ArchiveEntryMetadata(
                path: normalizedPath, compressionMethod: method,
                compressedSize: resolved.compressedSize, uncompressedSize: resolved.uncompressedSize,
                localHeaderOffset: resolved.localHeaderOffset,
                isSymlink: (unixMode & unixFileTypeMask) == unixSymlinkMode,
                isDirectory: rawName.hasSuffix("/"), unixMode: unixMode, crc32: crc32
            ))
            cursor = nextCursor
        }
        return entries
    }

    private static func resolveZIP64EntryFields(
        in reader: SafeDataReader,
        extraStart: Int,
        extraLength: Int,
        compressedSize32: UInt32,
        uncompressedSize32: UInt32,
        localHeaderOffset32: UInt32
    ) throws -> (compressedSize: UInt64, uncompressedSize: UInt64, localHeaderOffset: UInt64) {
        let needsUncomp = uncompressedSize32 == zip64Sentinel32
        let needsComp = compressedSize32 == zip64Sentinel32
        let needsOffset = localHeaderOffset32 == zip64Sentinel32
        guard needsUncomp || needsComp || needsOffset else {
            return (UInt64(compressedSize32), UInt64(uncompressedSize32), UInt64(localHeaderOffset32))
        }
        let (extraEnd, extraEndOverflow) = extraStart.addingReportingOverflow(extraLength)
        guard !extraEndOverflow, extraEnd <= reader.count else {
            throw fail("ZIP64 extra field bounds are invalid.", "ZIP64_EXTRA_BOUNDS")
        }
        var cursor = extraStart
        while cursor < extraEnd {
            let (dataStart, startOverflow) = cursor.addingReportingOverflow(4)
            guard !startOverflow, dataStart <= extraEnd,
                  let headerID = reader.readUInt16LE(at: cursor),
                  let dataSize = reader.readUInt16LE(at: cursor + 2) else {
                throw fail("Central directory extra field is truncated.", "ZIP64_EXTRA_MALFORMED")
            }
            let (recordEnd, endOverflow) = dataStart.addingReportingOverflow(Int(dataSize))
            guard !endOverflow, recordEnd <= extraEnd else {
                throw fail("Central directory extra field exceeds bounds.", "ZIP64_EXTRA_MALFORMED")
            }
            if headerID == zip64ExtraHeaderID {
                var fieldCursor = dataStart
                let uncomp = needsUncomp ? try readZIP64UInt64(in: reader, cursor: &fieldCursor, limit: recordEnd) : UInt64(uncompressedSize32)
                let comp = needsComp ? try readZIP64UInt64(in: reader, cursor: &fieldCursor, limit: recordEnd) : UInt64(compressedSize32)
                let offset = needsOffset ? try readZIP64UInt64(in: reader, cursor: &fieldCursor, limit: recordEnd) : UInt64(localHeaderOffset32)
                return (comp, uncomp, offset)
            }
            cursor = recordEnd
        }
        throw fail("Archive entry requires a ZIP64 extra field that is missing.", "ZIP64_EXTRA_MISSING")
    }

    private static func readZIP64UInt64(in reader: SafeDataReader, cursor: inout Int, limit: Int) throws -> UInt64 {
        let (next, overflow) = cursor.addingReportingOverflow(8)
        guard !overflow, next <= limit, let value = reader.readUInt64LE(at: cursor) else {
            throw fail("ZIP64 extra field is truncated.", "ZIP64_EXTRA_TRUNCATED")
        }
        cursor = next
        return value
    }

    public static func extractEntryData(
        _ entry: ArchiveEntryMetadata,
        from reader: SafeDataReader,
        maxEntryBytes: Int64
    ) throws -> Data {
        let safeMax = UInt64(max(0, maxEntryBytes))
        guard entry.localHeaderOffset <= UInt64(Int.max),
              entry.compressedSize <= UInt64(Int.max),
              entry.uncompressedSize <= safeMax else {
            throw fail("Archive entry header bounds invalid.", "ZIP_LOCAL_BOUNDS")
        }
        let localOffset = Int(entry.localHeaderOffset)
        guard reader.readUInt32LE(at: localOffset) == localHeaderSignature,
              let nameLen = reader.readUInt16LE(at: localOffset + 26),
              let extraLen = reader.readUInt16LE(at: localOffset + 28) else {
            throw fail("Local file header is malformed.", "ZIP_LOCAL_MALFORMED")
        }
        let (dataOffset, offsetOverflow) = localOffset.addingReportingOverflow(30 + Int(nameLen) + Int(extraLen))
        guard !offsetOverflow,
              let compressedSlice = reader.slice(at: dataOffset, length: Int(entry.compressedSize)) else {
            throw fail("Compressed payload is truncated.", "ZIP_DATA_TRUNCATED")
        }
        switch entry.compressionMethod {
        case 0:
            guard compressedSlice.count == Int(entry.uncompressedSize) else {
                throw fail("Stored entry size does not match header.", "ZIP_STORED_SIZE_MISMATCH")
            }
            return compressedSlice
        case 8:
            return try inflateRawDeflate(compressedSlice, expectedSize: Int(entry.uncompressedSize))
        default:
            throw fail("Unsupported ZIP compression method (\(entry.compressionMethod)).", "ZIP_UNSUPPORTED_METHOD")
        }
    }

    public static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        guard expectedSize > 0 else { throw fail("Negative entry size rejected.", "ZIP_NEGATIVE_SIZE") }
        let (capacity, capOverflow) = expectedSize.addingReportingOverflow(1)
        guard !capOverflow else { throw fail("Decompression buffer overflow.", "ZIP_DEFLATE_OVERFLOW") }
        var output = Data(count: capacity)
        let decodedCount: Int = output.withUnsafeMutableBytes { dstRaw in
            compressed.withUnsafeBytes { srcRaw in
                guard let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress,
                      let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dstPtr, capacity, srcPtr, compressed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decodedCount == expectedSize else {
            throw fail("Decompressed entry size did not match header (possible corruption or zip bomb).", "ZIP_DEFLATE_SIZE_MISMATCH")
        }
        return Data(output.prefix(decodedCount))
    }

    private static func readExact(from handle: FileHandle, count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var result = Data()
        result.reserveCapacity(count)
        while result.count < count {
            guard let chunk = try handle.read(upToCount: count - result.count), !chunk.isEmpty else {
                throw fail("Unexpected end of file while reading ZIP archive.", "ZIP_TRUNCATED")
            }
            result.append(chunk)
        }
        return result
    }

    private static func fail(_ summary: String, _ code: String) -> VelaError {
        VelaError.archiveUnsafe(summary: summary, code: code)
    }
}
