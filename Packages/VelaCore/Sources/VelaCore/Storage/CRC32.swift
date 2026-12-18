import Compression
import Foundation

/// Streaming IEEE 802.3 CRC-32 checksum (`0xEDB88320` reflected polynomial).
public struct StreamingCRC32: Sendable {
    private static let table: [UInt32] = {
        var entries = [UInt32](repeating: 0, count: 256)
        for index in 0..<256 {
            var crc = UInt32(index)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (0xEDB8_8320 ^ (crc >> 1)) : (crc >> 1)
            }
            entries[index] = crc
        }
        return entries
    }()

    private var state: UInt32 = 0xFFFF_FFFF

    public init() {}

    public mutating func update(_ bytes: UnsafeRawBufferPointer) {
        var crc = state
        let lookup = Self.table
        for byte in bytes {
            crc = (crc >> 8) ^ lookup[Int((crc ^ UInt32(byte)) & 0xFF)]
        }
        state = crc
    }

    public mutating func update(_ data: Data) {
        data.withUnsafeBytes { update($0) }
    }

    public func finalize() -> UInt32 {
        state ^ 0xFFFF_FFFF
    }

    public static func checksum(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
        var crc = StreamingCRC32()
        crc.update(bytes)
        return crc.finalize()
    }

    public static func checksum(_ data: Data) -> UInt32 {
        var crc = StreamingCRC32()
        crc.update(data)
        return crc.finalize()
    }
}

/// Namespace convenience for one-shot IEEE 802.3 CRC-32 checksums.
public enum VelaCRC32: Sendable {
    public static func checksum(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
        StreamingCRC32.checksum(bytes)
    }

    public static func checksum(_ data: Data) -> UInt32 {
        StreamingCRC32.checksum(data)
    }
}

/// Streaming RFC 1950 Adler-32 checksum (`65521` modulo).
public struct StreamingAdler32: Sendable {
    private static let modAdler: UInt32 = 65521
    private static let maxBlockLength = 4096

    private var s1: UInt32 = 1
    private var s2: UInt32 = 0

    public init() {}

    public mutating func update(_ bytes: UnsafeRawBufferPointer) {
        guard !bytes.isEmpty else { return }
        var a = s1
        var b = s2
        var index = 0
        let count = bytes.count
        while index < count {
            let blockEnd = min(index + Self.maxBlockLength, count)
            while index < blockEnd {
                a &+= UInt32(bytes[index])
                b &+= a
                index += 1
            }
            a %= Self.modAdler
            b %= Self.modAdler
        }
        s1 = a
        s2 = b
    }

    public mutating func update(_ data: Data) {
        data.withUnsafeBytes { update($0) }
    }

    public func finalize() -> UInt32 {
        (s2 << 16) | s1
    }

    public static func checksum(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
        var adler = StreamingAdler32()
        adler.update(bytes)
        return adler.finalize()
    }

    public static func checksum(_ data: Data) -> UInt32 {
        var adler = StreamingAdler32()
        adler.update(data)
        return adler.finalize()
    }
}

public enum ZIPArchiveError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    case crcMismatch(path: String, expected: UInt32, actual: UInt32)
    case corruptDeflateStream(path: String)
    case sizeMismatch(path: String, expected: UInt64, actual: UInt64)
    case unsupportedCompressionMethod(path: String, method: UInt16)
    case truncatedData(path: String)
    case malformedLocalHeader(path: String)
    case writeFailed(String)

    public var description: String {
        switch self {
        case let .crcMismatch(path, expected, actual):
            "CRC-32 mismatch for '\(path)' (expected \(String(format: "0x%08x", expected)), got \(String(format: "0x%08x", actual)))."
        case let .corruptDeflateStream(path):
            "Corrupt raw Deflate stream for '\(path)'."
        case let .sizeMismatch(path, expected, actual):
            "Decoded size mismatch for '\(path)' (expected \(expected) bytes, got \(actual))."
        case let .unsupportedCompressionMethod(path, method):
            "Unsupported ZIP compression method \(method) for '\(path)'."
        case let .truncatedData(path):
            "Truncated payload data for '\(path)'."
        case let .malformedLocalHeader(path):
            "Malformed ZIP local file header for '\(path)'."
        case let .writeFailed(reason):
            "ZIP archive write failed: \(reason)"
        }
    }

    public var errorDescription: String? { description }
}

internal struct ZIPByteWriter {
    var data: Data

    init(capacity: Int = 64) {
        var buffer = Data()
        buffer.reserveCapacity(capacity)
        self.data = buffer
    }

    mutating func write16(_ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    mutating func write32(_ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    mutating func write64(_ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    mutating func write(_ other: Data) {
        data.append(other)
    }
}

internal enum ZIPRawDeflateCodec: Sendable {
    static func decodeStream(
        from handle: FileHandle,
        compressedSize: UInt64,
        path: String,
        chunkSize: Int,
        crc: inout StreamingCRC32,
        onChunk: (Data) throws -> Void
    ) throws -> UInt64 {
        let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstBuf.deallocate() }
        let srcBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { srcBuf.deallocate() }

        var stream = compression_stream(dst_ptr: dstBuf, dst_size: 0, src_ptr: UnsafePointer(srcBuf), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZIPArchiveError.corruptDeflateStream(path: path)
        }
        defer { _ = compression_stream_destroy(&stream) }

        var remaining = compressedSize
        var decoded: UInt64 = 0
        var hitEnd = false

        while !hitEnd {
            if stream.src_size == 0 && remaining > 0 {
                let toRead = Int(min(UInt64(chunkSize), remaining))
                guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                    throw ZIPArchiveError.truncatedData(path: path)
                }
                chunk.copyBytes(to: srcBuf, count: chunk.count)
                stream.src_ptr = UnsafePointer(srcBuf)
                stream.src_size = chunk.count
                remaining -= UInt64(chunk.count)
            } else if stream.src_size == 0 {
                stream.src_ptr = UnsafePointer(srcBuf)
            }

            stream.dst_ptr = dstBuf
            stream.dst_size = chunkSize
            let flags: Int32 = (remaining == 0) ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let prevSrcSize = stream.src_size
            let status = compression_stream_process(&stream, flags)

            let produced = chunkSize - stream.dst_size
            if produced > 0 {
                let outData = Data(bytes: dstBuf, count: produced)
                crc.update(outData)
                decoded += UInt64(produced)
                try onChunk(outData)
            }

            switch status {
            case COMPRESSION_STATUS_OK:
                if produced == 0 && stream.src_size == prevSrcSize {
                    guard remaining > 0, stream.src_size < chunkSize else {
                        throw ZIPArchiveError.corruptDeflateStream(path: path)
                    }
                    let leftover = Data(bytes: stream.src_ptr, count: stream.src_size)
                    leftover.copyBytes(to: srcBuf, count: leftover.count)
                    let toRead = Int(min(UInt64(chunkSize - leftover.count), remaining))
                    guard let more = try handle.read(upToCount: toRead), !more.isEmpty else {
                        throw ZIPArchiveError.truncatedData(path: path)
                    }
                    more.copyBytes(to: srcBuf.advanced(by: leftover.count), count: more.count)
                    stream.src_ptr = UnsafePointer(srcBuf)
                    stream.src_size = leftover.count + more.count
                    remaining -= UInt64(more.count)
                }
            case COMPRESSION_STATUS_END:
                hitEnd = true
            default:
                throw ZIPArchiveError.corruptDeflateStream(path: path)
            }
        }
        return decoded
    }

    static func encodeStream(
        from src: FileHandle,
        to dst: FileHandle,
        chunkSize: Int
    ) throws -> (crc32: UInt32, uncompressedSize: UInt64, compressedSize: UInt64) {
        let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstBuf.deallocate() }
        let srcBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { srcBuf.deallocate() }

        var stream = compression_stream(dst_ptr: dstBuf, dst_size: 0, src_ptr: UnsafePointer(srcBuf), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZIPArchiveError.writeFailed("Unable to initialize Deflate encoder.")
        }
        defer { _ = compression_stream_destroy(&stream) }

        var crc = StreamingCRC32()
        var uncompressed: UInt64 = 0
        var compressed: UInt64 = 0
        var reachedEOF = false
        var finished = false

        while !finished {
            if stream.src_size == 0 && !reachedEOF {
                if let chunk = try src.read(upToCount: chunkSize), !chunk.isEmpty {
                    crc.update(chunk)
                    uncompressed += UInt64(chunk.count)
                    chunk.copyBytes(to: srcBuf, count: chunk.count)
                    stream.src_ptr = UnsafePointer(srcBuf)
                    stream.src_size = chunk.count
                } else {
                    reachedEOF = true
                    stream.src_ptr = UnsafePointer(srcBuf)
                }
            } else if stream.src_size == 0 {
                stream.src_ptr = UnsafePointer(srcBuf)
            }

            stream.dst_ptr = dstBuf
            stream.dst_size = chunkSize
            let flags: Int32 = reachedEOF ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let status = compression_stream_process(&stream, flags)

            let produced = chunkSize - stream.dst_size
            if produced > 0 {
                try dst.write(contentsOf: Data(bytes: dstBuf, count: produced))
                compressed += UInt64(produced)
            }

            switch status {
            case COMPRESSION_STATUS_OK: continue
            case COMPRESSION_STATUS_END: finished = true
            default: throw ZIPArchiveError.writeFailed("Deflate compression failed.")
            }
        }
        return (crc.finalize(), uncompressed, compressed)
    }
}
