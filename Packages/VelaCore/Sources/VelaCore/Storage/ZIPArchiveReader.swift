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

    public init(
        path: String,
        compressionMethod: UInt16,
        compressedSize: UInt64,
        uncompressedSize: UInt64,
        localHeaderOffset: UInt64,
        isSymlink: Bool,
        isDirectory: Bool
    ) {
        self.path = path
        self.compressionMethod = compressionMethod
        self.compressedSize = compressedSize
        self.uncompressedSize = uncompressedSize
        self.localHeaderOffset = localHeaderOffset
        self.isSymlink = isSymlink
        self.isDirectory = isDirectory
    }
}

/// Bounds-checked pure-Swift ZIP reader (EOCD, ZIP64 EOCD, Central Directory,
/// Local File Headers, Stored + RFC 1951 Deflate extraction).
public enum ZIPArchiveReader: Sendable {
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let zip64LocatorSignature: UInt32 = 0x07064b50
    private static let zip64EOCDSignature: UInt32 = 0x06064b50
    private static let centralDirSignature: UInt32 = 0x02014b50
    private static let localHeaderSignature: UInt32 = 0x04034b50
    private static let zip64ExtraHeaderID: UInt16 = 0x0001
    private static let zip64Sentinel32: UInt32 = 0xFFFF_FFFF
    private static let unixSymlinkMode: UInt16 = 0o120000
    private static let unixFileTypeMask: UInt16 = 0o170000

    public static func parseCentralDirectory(
        in reader: SafeDataReader,
        maxEntryCount: Int
    ) throws -> [ArchiveEntryMetadata] {
        guard reader.count >= 22 else {
            throw VelaError.archiveUnsafe(
                summary: "File is too small to be a valid ZIP/IPA archive.",
                code: "ZIP_TOO_SMALL"
            )
        }

        let maxSearchStart = max(0, reader.count - 65_557)
        var eocdOffset: Int?
        for offset in stride(from: reader.count - 22, through: maxSearchStart, by: -1) {
            if reader.readUInt32LE(at: offset) == eocdSignature,
               let commentLen = reader.readUInt16LE(at: offset + 20) {
                let (endPos, overflow) = offset.addingReportingOverflow(22 + Int(commentLen))
                if !overflow, endPos == reader.count {
                    eocdOffset = offset
                    break
                }
            }
        }
        guard let eocdOffset else {
            throw VelaError.archiveUnsafe(
                summary: "ZIP End of Central Directory record not found.",
                code: "ZIP_EOCD_NOT_FOUND"
            )
        }

        var entryCount = UInt64(reader.readUInt16LE(at: eocdOffset + 10) ?? 0)
        var cdSize = UInt64(reader.readUInt32LE(at: eocdOffset + 12) ?? 0)
        var cdOffset = UInt64(reader.readUInt32LE(at: eocdOffset + 16) ?? 0)

        if eocdOffset >= 20, reader.readUInt32LE(at: eocdOffset - 20) == zip64LocatorSignature {
            if let z64Offset = reader.readUInt64LE(at: eocdOffset - 12),
               z64Offset <= UInt64(Int.max),
               reader.readUInt32LE(at: Int(z64Offset)) == zip64EOCDSignature {
                let z = Int(z64Offset)
                entryCount = reader.readUInt64LE(at: z + 32) ?? entryCount
                cdSize = reader.readUInt64LE(at: z + 40) ?? cdSize
                cdOffset = reader.readUInt64LE(at: z + 48) ?? cdOffset
            }
        }

        let safeMaxEntries = UInt64(max(0, maxEntryCount))
        guard entryCount <= safeMaxEntries else {
            throw VelaError.archiveUnsafe(
                summary: "Archive entry count exceeds safety limit.",
                code: "ZIP_ENTRY_COUNT_EXCEEDED"
            )
        }
        guard cdOffset <= UInt64(Int.max), cdSize <= UInt64(Int.max) else {
            throw VelaError.archiveUnsafe(
                summary: "Central directory bounds overflow.",
                code: "ZIP_CD_OVERFLOW"
            )
        }
        let (cdEnd, cdEndOverflow) = Int(cdOffset).addingReportingOverflow(Int(cdSize))
        guard !cdEndOverflow, cdEnd <= reader.count else {
            throw VelaError.archiveUnsafe(
                summary: "Central directory extends past end of file.",
                code: "ZIP_CD_OUT_OF_BOUNDS"
            )
        }

        var entries: [ArchiveEntryMetadata] = []
        entries.reserveCapacity(Int(entryCount))
        var cursor = Int(cdOffset)

        for _ in 0..<Int(entryCount) {
            let (headerEnd, hdrOverflow) = cursor.addingReportingOverflow(46)
            guard !hdrOverflow, headerEnd <= cdEnd,
                  reader.readUInt32LE(at: cursor) == centralDirSignature,
                  let method = reader.readUInt16LE(at: cursor + 10),
                  let comp32 = reader.readUInt32LE(at: cursor + 20),
                  let uncomp32 = reader.readUInt32LE(at: cursor + 24),
                  let nameLen = reader.readUInt16LE(at: cursor + 28),
                  let extraLen = reader.readUInt16LE(at: cursor + 30),
                  let commentLen = reader.readUInt16LE(at: cursor + 32),
                  let extAttrs = reader.readUInt32LE(at: cursor + 38),
                  let localOff32 = reader.readUInt32LE(at: cursor + 42) else {
                throw VelaError.archiveUnsafe(
                    summary: "Central directory entry is malformed.",
                    code: "ZIP_CD_MALFORMED"
                )
            }

            let variableLen = Int(nameLen) + Int(extraLen) + Int(commentLen)
            let (extraStart, extraStartOverflow) = headerEnd.addingReportingOverflow(Int(nameLen))
            let (nextCursor, nextOverflow) = headerEnd.addingReportingOverflow(variableLen)
            guard !extraStartOverflow, !nextOverflow, extraStart <= nextCursor, nextCursor <= cdEnd,
                  let rawName = reader.readUTF8String(at: headerEnd, length: Int(nameLen)) else {
                throw VelaError.archiveUnsafe(
                    summary: "Archive entry path is unreadable.",
                    code: "ZIP_ENTRY_PATH_UNREADABLE"
                )
            }

            let resolvedFields = try resolveZIP64EntryFields(
                in: reader,
                extraStart: extraStart,
                extraLength: Int(extraLen),
                compressedSize32: comp32,
                uncompressedSize32: uncomp32,
                localHeaderOffset32: localOff32
            )

            let components = try SafePath.validatedRelativeComponents(from: rawName)
            let normalizedPath = components.joined(separator: "/")
            let unixMode = UInt16((extAttrs >> 16) & 0xFFFF)
            let isSymlink = (unixMode & unixFileTypeMask) == unixSymlinkMode
            let isDirectory = rawName.hasSuffix("/")

            entries.append(ArchiveEntryMetadata(
                path: normalizedPath,
                compressionMethod: method,
                compressedSize: resolvedFields.compressedSize,
                uncompressedSize: resolvedFields.uncompressedSize,
                localHeaderOffset: resolvedFields.localHeaderOffset,
                isSymlink: isSymlink,
                isDirectory: isDirectory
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
            throw VelaError.archiveUnsafe(summary: "ZIP64 extra field bounds are invalid.", code: "ZIP64_EXTRA_BOUNDS")
        }

        var cursor = extraStart
        while cursor < extraEnd {
            let (dataStart, startOverflow) = cursor.addingReportingOverflow(4)
            guard !startOverflow, dataStart <= extraEnd,
                  let headerID = reader.readUInt16LE(at: cursor),
                  let dataSize = reader.readUInt16LE(at: cursor + 2) else {
                throw VelaError.archiveUnsafe(summary: "Central directory extra field is truncated.", code: "ZIP64_EXTRA_MALFORMED")
            }
            let (recordEnd, endOverflow) = dataStart.addingReportingOverflow(Int(dataSize))
            guard !endOverflow, recordEnd <= extraEnd else {
                throw VelaError.archiveUnsafe(summary: "Central directory extra field exceeds bounds.", code: "ZIP64_EXTRA_MALFORMED")
            }

            if headerID == zip64ExtraHeaderID {
                var fieldCursor = dataStart
                var uncomp = UInt64(uncompressedSize32)
                var comp = UInt64(compressedSize32)
                var offset = UInt64(localHeaderOffset32)

                if needsUncomp {
                    uncomp = try readZIP64UInt64(in: reader, cursor: &fieldCursor, limit: recordEnd)
                }
                if needsComp {
                    comp = try readZIP64UInt64(in: reader, cursor: &fieldCursor, limit: recordEnd)
                }
                if needsOffset {
                    offset = try readZIP64UInt64(in: reader, cursor: &fieldCursor, limit: recordEnd)
                }
                return (comp, uncomp, offset)
            }
            cursor = recordEnd
        }

        throw VelaError.archiveUnsafe(
            summary: "Archive entry requires a ZIP64 extra field that is missing.",
            code: "ZIP64_EXTRA_MISSING"
        )
    }

    private static func readZIP64UInt64(in reader: SafeDataReader, cursor: inout Int, limit: Int) throws -> UInt64 {
        let (next, overflow) = cursor.addingReportingOverflow(8)
        guard !overflow, next <= limit, let value = reader.readUInt64LE(at: cursor) else {
            throw VelaError.archiveUnsafe(summary: "ZIP64 extra field is truncated.", code: "ZIP64_EXTRA_TRUNCATED")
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
            throw VelaError.archiveUnsafe(
                summary: "Archive entry header bounds invalid.",
                code: "ZIP_LOCAL_BOUNDS"
            )
        }
        let localOffset = Int(entry.localHeaderOffset)
        guard reader.readUInt32LE(at: localOffset) == localHeaderSignature,
              let nameLen = reader.readUInt16LE(at: localOffset + 26),
              let extraLen = reader.readUInt16LE(at: localOffset + 28) else {
            throw VelaError.archiveUnsafe(
                summary: "Local file header is malformed.",
                code: "ZIP_LOCAL_MALFORMED"
            )
        }
        let headerSize = 30 + Int(nameLen) + Int(extraLen)
        let (dataOffset, offsetOverflow) = localOffset.addingReportingOverflow(headerSize)
        guard !offsetOverflow,
              let compressedSlice = reader.slice(at: dataOffset, length: Int(entry.compressedSize)) else {
            throw VelaError.archiveUnsafe(
                summary: "Compressed payload is truncated.",
                code: "ZIP_DATA_TRUNCATED"
            )
        }

        switch entry.compressionMethod {
        case 0:
            guard compressedSlice.count == Int(entry.uncompressedSize) else {
                throw VelaError.archiveUnsafe(
                    summary: "Stored entry size does not match header.",
                    code: "ZIP_STORED_SIZE_MISMATCH"
                )
            }
            return compressedSlice
        case 8:
            return try inflateRawDeflate(compressedSlice, expectedSize: Int(entry.uncompressedSize))
        default:
            throw VelaError.archiveUnsafe(
                summary: "Unsupported ZIP compression method (\(entry.compressionMethod)).",
                code: "ZIP_UNSUPPORTED_METHOD"
            )
        }
    }

    public static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        guard expectedSize > 0 else {
            throw VelaError.archiveUnsafe(summary: "Negative entry size rejected.", code: "ZIP_NEGATIVE_SIZE")
        }
        let (capacity, capOverflow) = expectedSize.addingReportingOverflow(1)
        guard !capOverflow else {
            throw VelaError.archiveUnsafe(summary: "Decompression buffer overflow.", code: "ZIP_DEFLATE_OVERFLOW")
        }
        var output = Data(count: capacity)
        let decodedCount: Int = output.withUnsafeMutableBytes { dstRaw in
            compressed.withUnsafeBytes { srcRaw in
                guard let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress,
                      let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(
                    dstPtr,
                    capacity,
                    srcPtr,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount == expectedSize else {
            throw VelaError.archiveUnsafe(
                summary: "Decompressed entry size did not match header (possible corruption or zip bomb).",
                code: "ZIP_DEFLATE_SIZE_MISMATCH"
            )
        }
        return Data(output.prefix(decodedCount))
    }
}
