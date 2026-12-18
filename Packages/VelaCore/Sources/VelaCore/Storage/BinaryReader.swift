import Foundation

/// Bounds-checked binary reader that never assumes `Data.startIndex == 0`
/// and guards every offset calculation against integer overflow.
public struct SafeDataReader: Sendable {
    private let data: Data

    public init(data: Data) {
        self.data = data
    }

    public var count: Int {
        data.count
    }

    public func slice(at relativeOffset: Int, length: Int) -> Data? {
        guard relativeOffset >= 0, length >= 0 else { return nil }
        let (endRelative, overflow) = relativeOffset.addingReportingOverflow(length)
        guard !overflow, endRelative <= data.count else { return nil }
        let start = data.startIndex + relativeOffset
        let end = data.startIndex + endRelative
        return Data(data[start..<end])
    }

    public func readUInt8(at relativeOffset: Int) -> UInt8? {
        guard relativeOffset >= 0, relativeOffset < data.count else { return nil }
        return data[data.startIndex + relativeOffset]
    }

    public func readUInt16LE(at relativeOffset: Int) -> UInt16? {
        guard let bytes = readFixedBytes(at: relativeOffset, count: 2) else { return nil }
        return UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
    }

    public func readUInt32LE(at relativeOffset: Int) -> UInt32? {
        guard let bytes = readFixedBytes(at: relativeOffset, count: 4) else { return nil }
        return UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
    }

    public func readUInt64LE(at relativeOffset: Int) -> UInt64? {
        guard let low = readUInt32LE(at: relativeOffset),
              let high = readUInt32LE(at: relativeOffset + 4) else {
            return nil
        }
        return UInt64(low) | (UInt64(high) << 32)
    }

    public func readUInt16BE(at relativeOffset: Int) -> UInt16? {
        guard let bytes = readFixedBytes(at: relativeOffset, count: 2) else { return nil }
        return (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
    }

    public func readUInt32BE(at relativeOffset: Int) -> UInt32? {
        guard let bytes = readFixedBytes(at: relativeOffset, count: 4) else { return nil }
        return (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
    }

    public func readUInt64BE(at relativeOffset: Int) -> UInt64? {
        guard let high = readUInt32BE(at: relativeOffset),
              let low = readUInt32BE(at: relativeOffset + 4) else {
            return nil
        }
        return (UInt64(high) << 32) | UInt64(low)
    }

    public func readCString(at relativeOffset: Int, maxLength: Int = 1024) -> String? {
        guard relativeOffset >= 0, relativeOffset < data.count, maxLength > 0 else { return nil }
        let limit = min(data.count - relativeOffset, maxLength)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(min(limit, 64))
        for idx in 0..<limit {
            let byte = data[data.startIndex + relativeOffset + idx]
            if byte == 0 {
                return String(bytes: bytes, encoding: .utf8)
            }
            bytes.append(byte)
        }
        return nil
    }

    public func readUTF8String(at relativeOffset: Int, length: Int) -> String? {
        guard let slice = slice(at: relativeOffset, length: length) else { return nil }
        return String(data: slice, encoding: .utf8)
    }

    private func readFixedBytes(at relativeOffset: Int, count byteCount: Int) -> [UInt8]? {
        guard relativeOffset >= 0 else { return nil }
        let (endRelative, overflow) = relativeOffset.addingReportingOverflow(byteCount)
        guard !overflow, endRelative <= data.count else { return nil }
        let start = data.startIndex + relativeOffset
        let end = data.startIndex + endRelative
        return Array(data[start..<end])
    }
}
