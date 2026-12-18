import Compression
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum CgBINormalizationError: Error, Sendable, Equatable {
    case invalidPNGSignature
    case missingIHDR
    case unsupportedColorFormat
    case decompressionFailed
    case corruptChunk
}

/// Detects and normalizes Apple proprietary `CgBI` ("crushed") PNG files
/// extracted from `.ipa` bundles into standard sRGB PNG files.
public struct CgBIPNGNormalizer: Sendable {
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let typeCgBI: UInt32 = 0x4367_4249 // "CgBI"
    private static let typeIHDR: UInt32 = 0x4948_4452 // "IHDR"
    private static let typeIDAT: UInt32 = 0x4944_4154 // "IDAT"
    private static let typeIEND: UInt32 = 0x4945_4E44 // "IEND"
    private static let typeIDOT: UInt32 = 0x6944_4F54 // "iDOT"
    private static let maxDimension = 16_384
    private static let maxRawScanlineBytes = 64 * 1024 * 1024

    private static let crc32Table: [UInt32] = (0..<256).map { index in
        var v = UInt32(index)
        for _ in 0..<8 { v = (v & 1) != 0 ? (0xEDB8_8320 ^ (v >> 1)) : (v >> 1) }
        return v
    }

    private struct ChunkSpan { let type: UInt32; let payloadStart: Int; let payloadEnd: Int }

    /// Returns `true` when `data` begins with the PNG signature followed by a `CgBI` chunk.
    public static func isCgBI(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard raw.count >= 20 else { return false }
            let buf = raw.bindMemory(to: UInt8.self)
            for idx in 0..<8 where buf[idx] != pngSignature[idx] { return false }
            let firstType = (UInt32(buf[12]) << 24) | (UInt32(buf[13]) << 16)
                | (UInt32(buf[14]) << 8) | UInt32(buf[15])
            return firstType == typeCgBI
        }
    }

    /// Reads pixel dimensions from the PNG `IHDR` chunk (supports both standard and `CgBI` PNGs).
    public static func readPNGDimensions(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        guard hasPNGSignature(bytes) else { return nil }
        return try? findIHDRDimensions(in: bytes)
    }

    /// Normalizes a PNG payload. Standard PNGs are validated and returned untouched;
    /// `CgBI` PNGs attempt native ImageIO conversion first and fall back to pure Swift.
    public static func normalize(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard hasPNGSignature(bytes) else { throw CgBINormalizationError.invalidPNGSignature }
        if !isCgBI(data) {
            _ = try findIHDRDimensions(in: bytes)
            return data
        }
        if let imageIOResult = tryNormalizeWithImageIO(data) { return imageIOResult }
        return try normalizePureSwift(data)
    }

    /// Pure-Swift Apple `CgBI` PNG decoder and standard RFC 2083/1950 PNG re-encoder.
    public static func normalizePureSwift(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard hasPNGSignature(bytes) else { throw CgBINormalizationError.invalidPNGSignature }

        var offset = 8
        var sawCgBI = false
        var sawIDAT = false
        var ihdrPayload: [UInt8]?
        var concatenatedIDAT: [UInt8] = []
        var preIDAT: [(type: UInt32, payload: [UInt8])] = []
        var postIDAT: [(type: UInt32, payload: [UInt8])] = []

        while let span = try readNextChunk(in: bytes, offset: &offset) {
            switch span.type {
            case typeCgBI: sawCgBI = true
            case typeIDOT: break // Strip Apple iDOT multi-threaded decode hint chunk.
            case typeIHDR:
                guard span.payloadEnd - span.payloadStart == 13 else { throw CgBINormalizationError.corruptChunk }
                ihdrPayload = Array(bytes[span.payloadStart..<span.payloadEnd])
            case typeIDAT:
                sawIDAT = true
                concatenatedIDAT.append(contentsOf: bytes[span.payloadStart..<span.payloadEnd])
            case typeIEND: offset = bytes.count
            default:
                let chunk = (span.type, Array(bytes[span.payloadStart..<span.payloadEnd]))
                if sawIDAT { postIDAT.append(chunk) } else { preIDAT.append(chunk) }
            }
        }

        guard let ihdr = ihdrPayload else { throw CgBINormalizationError.missingIHDR }
        let width = Int(readUInt32BE(ihdr, at: 0))
        let height = Int(readUInt32BE(ihdr, at: 4))
        guard width > 0, height > 0 else { throw CgBINormalizationError.corruptChunk }
        if !sawCgBI { return data }

        let bitDepth = ihdr[8], colorType = ihdr[9]
        guard bitDepth == 8, colorType == 2 || colorType == 6,
              ihdr[10] == 0, ihdr[11] == 0, ihdr[12] == 0 else {
            throw CgBINormalizationError.unsupportedColorFormat
        }
        guard width <= maxDimension, height <= maxDimension, !concatenatedIDAT.isEmpty else {
            throw CgBINormalizationError.decompressionFailed
        }

        let bpp = colorType == 6 ? 4 : 3
        let (rowBytes, rowOv) = width.multipliedReportingOverflow(by: bpp)
        let (stride, strideOv) = rowBytes.addingReportingOverflow(1)
        let (expectedRawSize, totalOv) = stride.multipliedReportingOverflow(by: height)
        guard !rowOv, !strideOv, !totalOv, expectedRawSize <= maxRawScanlineBytes else {
            throw CgBINormalizationError.decompressionFailed
        }

        let inflated = try inflateRawDeflate(concatenatedIDAT, expectedSize: expectedRawSize)
        let scanlines = try unfilterAndConvertCgBI(raw: inflated, width: width, height: height, colorType: colorType)
        let deflated = try deflateRaw(scanlines)
        let zlibIDAT = wrapZlib(rawDeflated: deflated, uncompressed: scanlines)

        var output: [UInt8] = []
        output.reserveCapacity(8 + 25 + zlibIDAT.count + 64)
        output.append(contentsOf: pngSignature)
        appendChunk(type: typeIHDR, payload: ihdr, to: &output)
        for chunk in preIDAT { appendChunk(type: chunk.type, payload: chunk.payload, to: &output) }
        appendChunk(type: typeIDAT, payload: zlibIDAT, to: &output)
        for chunk in postIDAT { appendChunk(type: chunk.type, payload: chunk.payload, to: &output) }
        appendChunk(type: typeIEND, payload: [], to: &output)
        return Data(output)
    }

    private static func tryNormalizeWithImageIO(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let mutableData = CFDataCreateMutable(kCFAllocatorDefault, 0),
              let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        let length = CFDataGetLength(mutableData)
        guard length > 0, let ptr = CFDataGetBytePtr(mutableData) else { return nil }
        let result = Data(bytes: ptr, count: length)
        guard !isCgBI(result), readPNGDimensions(result) != nil else { return nil }
        return result
    }

    private static func findIHDRDimensions(in bytes: [UInt8]) throws -> (width: Int, height: Int) {
        var offset = 8
        while let span = try readNextChunk(in: bytes, offset: &offset) {
            if span.type == typeIHDR {
                guard span.payloadEnd - span.payloadStart == 13 else {
                    throw CgBINormalizationError.corruptChunk
                }
                let width = Int(readUInt32BE(bytes, at: span.payloadStart))
                let height = Int(readUInt32BE(bytes, at: span.payloadStart + 4))
                guard width > 0, height > 0 else { throw CgBINormalizationError.corruptChunk }
                return (width, height)
            }
            if span.type == typeIEND { break }
        }
        throw CgBINormalizationError.missingIHDR
    }

    private static func readNextChunk(in bytes: [UInt8], offset: inout Int) throws -> ChunkSpan? {
        guard offset < bytes.count else { return nil }
        let (headerEnd, headerOv) = offset.addingReportingOverflow(12)
        guard !headerOv, headerEnd <= bytes.count else { throw CgBINormalizationError.corruptChunk }
        let length = readUInt32BE(bytes, at: offset)
        guard length <= 0x7FFF_FFFF else { throw CgBINormalizationError.corruptChunk }
        let payloadStart = offset + 8
        let (payloadEnd, payloadOv) = payloadStart.addingReportingOverflow(Int(length))
        let (nextOffset, nextOv) = payloadEnd.addingReportingOverflow(4)
        guard !payloadOv, !nextOv, nextOffset <= bytes.count else {
            throw CgBINormalizationError.corruptChunk
        }
        let type = readUInt32BE(bytes, at: offset + 4)
        offset = nextOffset
        return ChunkSpan(type: type, payloadStart: payloadStart, payloadEnd: payloadEnd)
    }

    private static func unfilterAndConvertCgBI(raw: [UInt8], width: Int, height: Int, colorType: UInt8) throws -> [UInt8] {
        let bpp = colorType == 6 ? 4 : 3
        let rowBytes = width * bpp
        let stride = rowBytes + 1
        var prev = [UInt8](repeating: 0, count: rowBytes)
        var curr = [UInt8](repeating: 0, count: rowBytes)
        var out = [UInt8](repeating: 0, count: height * stride)

        for row in 0..<height {
            let filterType = raw[row * stride]
            let srcBase = row * stride + 1
            for col in 0..<rowBytes {
                let rawByte = raw[srcBase + col]
                let a: UInt8 = col >= bpp ? curr[col - bpp] : 0
                let b: UInt8 = row > 0 ? prev[col] : 0
                let c: UInt8 = (row > 0 && col >= bpp) ? prev[col - bpp] : 0
                switch filterType {
                case 0: curr[col] = rawByte
                case 1: curr[col] = rawByte &+ a
                case 2: curr[col] = rawByte &+ b
                case 3: curr[col] = rawByte &+ UInt8((Int(a) + Int(b)) >> 1)
                case 4: curr[col] = rawByte &+ paethPredictor(a, b, c)
                default: throw CgBINormalizationError.corruptChunk
                }
            }

            let dstBase = row * stride + 1
            out[row * stride] = 0
            if colorType == 2 {
                for px in 0..<width {
                    let i = px * 3
                    out[dstBase + i] = curr[i + 2]
                    out[dstBase + i + 1] = curr[i + 1]
                    out[dstBase + i + 2] = curr[i]
                }
            } else {
                for px in 0..<width {
                    let i = px * 4
                    let b = curr[i], g = curr[i + 1], r = curr[i + 2], a = curr[i + 3]
                    if a == 0 {
                        out[dstBase + i] = 0; out[dstBase + i + 1] = 0
                        out[dstBase + i + 2] = 0; out[dstBase + i + 3] = 0
                    } else if a == 255 {
                        out[dstBase + i] = r; out[dstBase + i + 1] = g
                        out[dstBase + i + 2] = b; out[dstBase + i + 3] = 255
                    } else {
                        let alpha = Int(a), half = alpha / 2
                        out[dstBase + i] = UInt8(min(255, (Int(r) * 255 + half) / alpha))
                        out[dstBase + i + 1] = UInt8(min(255, (Int(g) * 255 + half) / alpha))
                        out[dstBase + i + 2] = UInt8(min(255, (Int(b) * 255 + half) / alpha))
                        out[dstBase + i + 3] = a
                    }
                }
            }
            swap(&prev, &curr)
        }
        return out
    }

    private static func paethPredictor(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> UInt8 {
        let ia = Int(a), ib = Int(b), ic = Int(c)
        let p = ia + ib - ic
        let pa = abs(p - ia), pb = abs(p - ib), pc = abs(p - ic)
        if pa <= pb && pa <= pc { return a }
        return pb <= pc ? b : c
    }

    private static func inflateRawDeflate(_ compressed: [UInt8], expectedSize: Int) throws -> [UInt8] {
        guard !compressed.isEmpty, expectedSize > 0 else { throw CgBINormalizationError.decompressionFailed }
        let (capacity, overflow) = expectedSize.addingReportingOverflow(1)
        guard !overflow else { throw CgBINormalizationError.decompressionFailed }
        var output = [UInt8](repeating: 0, count: capacity)
        let decoded = output.withUnsafeMutableBufferPointer { dst in
            compressed.withUnsafeBufferPointer { src in
                guard let dstPtr = dst.baseAddress, let srcPtr = src.baseAddress else { return 0 }
                return compression_decode_buffer(dstPtr, capacity, srcPtr, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded == expectedSize else { throw CgBINormalizationError.decompressionFailed }
        return Array(output.prefix(decoded))
    }

    private static func deflateRaw(_ input: [UInt8]) throws -> [UInt8] {
        guard !input.isEmpty else { throw CgBINormalizationError.decompressionFailed }
        let capacity = input.count + (input.count / 100) + 1024
        var output = [UInt8](repeating: 0, count: capacity)
        let encoded = output.withUnsafeMutableBufferPointer { dst in
            input.withUnsafeBufferPointer { src in
                guard let dstPtr = dst.baseAddress, let srcPtr = src.baseAddress else { return 0 }
                return compression_encode_buffer(dstPtr, capacity, srcPtr, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard encoded > 0 else { throw CgBINormalizationError.decompressionFailed }
        return Array(output.prefix(encoded))
    }

    private static func wrapZlib(rawDeflated: [UInt8], uncompressed: [UInt8]) -> [UInt8] {
        var result: [UInt8] = [0x78, 0x9C]
        result.reserveCapacity(rawDeflated.count + 6)
        result.append(contentsOf: rawDeflated)
        appendUInt32BE(adler32(uncompressed), to: &result)
        return result
    }

    private static func appendChunk(type: UInt32, payload: [UInt8], to output: inout [UInt8]) {
        var typeBytes: [UInt8] = []
        appendUInt32BE(type, to: &typeBytes)
        appendUInt32BE(UInt32(payload.count), to: &output)
        output.append(contentsOf: typeBytes)
        output.append(contentsOf: payload)
        appendUInt32BE(crc32(typeBytes: typeBytes, payload: payload), to: &output)
    }

    private static func adler32(_ bytes: [UInt8]) -> UInt32 {
        let modAdler: UInt32 = 65_521
        var s1: UInt32 = 1, s2: UInt32 = 0, idx = 0
        while idx < bytes.count {
            let end = min(idx + 5552, bytes.count)
            while idx < end { s1 &+= UInt32(bytes[idx]); s2 &+= s1; idx += 1 }
            s1 %= modAdler; s2 %= modAdler
        }
        return (s2 << 16) | s1
    }

    private static func crc32(typeBytes: [UInt8], payload: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in typeBytes { crc = crc32Table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        for byte in payload { crc = crc32Table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }

    private static func hasPNGSignature(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 8 else { return false }
        for idx in 0..<8 where bytes[idx] != pngSignature[idx] { return false }
        return true
    }

    private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    private static func appendUInt32BE(_ value: UInt32, to bytes: inout [UInt8]) {
        bytes.append(contentsOf: [
            UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)
        ])
    }
}
