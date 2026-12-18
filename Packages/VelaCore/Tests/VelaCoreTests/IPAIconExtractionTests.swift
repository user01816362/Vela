import Compression
import CoreGraphics
import Foundation
import ImageIO
import Testing
import VelaCore

@Suite("CgBIPNGNormalizer Pure-Swift & ImageIO Normalization")
struct CgBIPNGNormalizerTests {
    @Test("Pure-Swift normalizer converts synthetic RGBA CgBI PNG with mixed filters into valid standard PNG")
    func normalizeSyntheticRGBACgBI() throws {
        // 4x4 premultiplied BGRA pixels covering opaque, semi-transparent, and transparent cases.
        let row0: [UInt8] = [
            30, 40, 220, 255,   // Opaque red (RGBA 220, 40, 30, 255)
            60, 200, 20, 255,   // Opaque green (RGBA 20, 200, 60, 255)
            120, 50, 10, 128,   // Semi-transparent blue (unpremultiplied RGBA 20, 100, 239, 128)
            0, 0, 0, 0          // Fully transparent
        ]
        let row1: [UInt8] = Array(repeating: [UInt8]([210, 32, 160, 255]), count: 4).flatMap { $0 }
        let row2: [UInt8] = Array(repeating: [UInt8]([40, 180, 245, 255]), count: 4).flatMap { $0 }
        let row3: [UInt8] = Array(repeating: [UInt8]([165, 175, 18, 255]), count: 4).flatMap { $0 }

        let cgbi = try PNGTestFixture.makeCgBIPNG(
            width: 4,
            height: 4,
            colorType: 6,
            rows: [row0, row1, row2, row3],
            filterTypes: [0, 1, 2, 4],
            includeIDOT: true
        )

        #expect(CgBIPNGNormalizer.isCgBI(cgbi))
        let dimsBefore = CgBIPNGNormalizer.readPNGDimensions(cgbi)
        #expect(dimsBefore?.width == 4)
        #expect(dimsBefore?.height == 4)

        let normalized = try CgBIPNGNormalizer.normalizePureSwift(cgbi)
        #expect(!CgBIPNGNormalizer.isCgBI(normalized))

        let chunks = try PNGTestFixture.parseAndVerifyChunks(normalized)
        let types = chunks.map(\.type)
        #expect(types == ["IHDR", "IDAT", "IEND"])
        #expect(!types.contains("CgBI"))
        #expect(!types.contains("iDOT"))

        let idat = try #require(chunks.first(where: { $0.type == "IDAT" })?.payload)
        #expect(idat.count > 6)
        #expect(idat[0] == 0x78)
        #expect(idat[1] == 0x9C)

        let expectedRawSize = 4 * (1 + 16)
        let rawDeflate = Array(idat[2..<(idat.count - 4)])
        let inflated = try PNGTestFixture.inflateRaw(rawDeflate, expectedSize: expectedRawSize)
        let expectedAdler = PNGTestFixture.adler32(inflated)
        let storedAdler = PNGTestFixture.readUInt32BE(idat, at: idat.count - 4)
        #expect(storedAdler == expectedAdler)

        // Verify filter byte 0 and exact unpremultiplied RGBA output on every row.
        #expect(inflated[0] == 0)
        #expect(Array(inflated[1..<5]) == [220, 40, 30, 255])
        #expect(Array(inflated[5..<9]) == [20, 200, 60, 255])
        #expect(Array(inflated[9..<13]) == [20, 100, 239, 128])
        #expect(Array(inflated[13..<17]) == [0, 0, 0, 0])
        #expect(Array(inflated[18..<22]) == [160, 32, 210, 255])
        #expect(Array(inflated[35..<39]) == [245, 180, 40, 255])
        #expect(Array(inflated[52..<56]) == [18, 175, 165, 255])

        // Prove Apple ImageIO decodes the re-encoded standard PNG cleanly.
        let source = try #require(CGImageSourceCreateWithData(normalized as CFData, nil))
        let cgImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(cgImage.width == 4)
        #expect(cgImage.height == 4)

        // Verify top-level normalize(_:) also yields a decodable non-CgBI 4x4 PNG.
        let topLevelNormalized = try CgBIPNGNormalizer.normalize(cgbi)
        #expect(!CgBIPNGNormalizer.isCgBI(topLevelNormalized))
        let topLevelDims = CgBIPNGNormalizer.readPNGDimensions(topLevelNormalized)
        #expect(topLevelDims?.width == 4)
        #expect(topLevelDims?.height == 4)
    }

    @Test("Pure-Swift normalizer converts RGB (colorType 2) CgBI PNG with Average filter")
    func normalizeSyntheticRGBCgBIWithAverageFilter() throws {
        let row0: [UInt8] = [10, 50, 200, 210, 140, 30]   // BGR -> RGB (200,50,10), (30,140,210)
        let row1: [UInt8] = [100, 90, 80, 75, 250, 15]    // BGR -> RGB (80,90,100), (15,250,75)

        let cgbi = try PNGTestFixture.makeCgBIPNG(
            width: 2,
            height: 2,
            colorType: 2,
            rows: [row0, row1],
            filterTypes: [0, 3],
            includeIDOT: false
        )

        let normalized = try CgBIPNGNormalizer.normalizePureSwift(cgbi)
        #expect(!CgBIPNGNormalizer.isCgBI(normalized))

        let chunks = try PNGTestFixture.parseAndVerifyChunks(normalized)
        let idat = try #require(chunks.first(where: { $0.type == "IDAT" })?.payload)
        let inflated = try PNGTestFixture.inflateRaw(Array(idat[2..<(idat.count - 4)]), expectedSize: 2 * (1 + 6))
        #expect(Array(inflated[1..<7]) == [200, 50, 10, 30, 140, 210])
        #expect(Array(inflated[8..<14]) == [80, 90, 100, 15, 250, 75])

        let source = try #require(CGImageSourceCreateWithData(normalized as CFData, nil))
        let cgImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(cgImage.width == 2)
        #expect(cgImage.height == 2)
    }

    @Test("Standard PNG passes through untouched while malformed inputs throw typed errors")
    func standardPassthroughAndErrorHandling() throws {
        let cgbi = try PNGTestFixture.makeCgBIPNG(
            width: 2,
            height: 2,
            colorType: 6,
            rows: [
                [10, 20, 200, 255, 10, 20, 200, 255],
                [10, 20, 200, 255, 10, 20, 200, 255]
            ],
            filterTypes: [0, 0],
            includeIDOT: false
        )
        let standardPNG = try CgBIPNGNormalizer.normalizePureSwift(cgbi)
        let untouched = try CgBIPNGNormalizer.normalize(standardPNG)
        #expect(untouched == standardPNG)

        #expect(throws: CgBINormalizationError.invalidPNGSignature) {
            _ = try CgBIPNGNormalizer.normalize(Data([0x00, 0x01, 0x02, 0x03]))
        }

        let signatureOnly = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(throws: CgBINormalizationError.missingIHDR) {
            _ = try CgBIPNGNormalizer.normalize(signatureOnly)
        }

        // CgBI with indexed colorType 3 is rejected by pure-Swift normalizer.
        let indexedCgBI = PNGTestFixture.makeRawPNG(chunks: [
            ("CgBI", [0x50, 0x00, 0x20, 0x02]),
            ("IHDR", [0, 0, 0, 2, 0, 0, 0, 2, 8, 3, 0, 0, 0]),
            ("IDAT", [0x01, 0x02]),
            ("IEND", [])
        ])
        #expect(throws: CgBINormalizationError.unsupportedColorFormat) {
            _ = try CgBIPNGNormalizer.normalizePureSwift(indexedCgBI)
        }
    }
}

@Suite("IPAIconExtractor Archive Selection & Normalization")
struct IPAIconExtractorTests {
    private let extractor = IPAIconExtractor()

    @Test("Selects highest-scale @3x primary icon from Info.plist and normalizes CgBI bytes")
    func prefers3xIconAndNormalizesCgBI() throws {
        let icon2x = try PNGTestFixture.makeStandardPNG(width: 2, height: 2, rgba: (30, 120, 220, 255))
        let icon3xCgBI = try PNGTestFixture.makeCgBIPNG(
            width: 3,
            height: 3,
            colorType: 6,
            rows: Array(repeating: Array(repeating: [UInt8]([230, 110, 25, 255]), count: 3).flatMap { $0 }, count: 3),
            filterTypes: [0, 1, 2],
            includeIDOT: true
        )
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.demo",
            "CFBundleIcons": [
                "CFBundlePrimaryIcon": [
                    "CFBundleIconName": "AppIcon",
                    "CFBundleIconFiles": ["AppIcon60x60"]
                ]
            ]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)

        let ipaData = ZIPTestFixture.makeArchive(entries: [
            ("Payload/Demo.app/Info.plist", plistData),
            ("Payload/Demo.app/AppIcon60x60@2x.png", icon2x),
            ("Payload/Demo.app/AppIcon60x60@3x.png", icon3xCgBI)
        ])

        let result = try extractor.extractPrimaryIcon(from: ipaData)
        guard case let .extracted(pngData, sourcePath, width, height) = result else {
            Issue.record("Expected .extracted result, got \(result)")
            return
        }
        #expect(sourcePath == "Payload/Demo.app/AppIcon60x60@3x.png")
        #expect(width == 3)
        #expect(height == 3)
        #expect(!CgBIPNGNormalizer.isCgBI(pngData))

        let source = try #require(CGImageSourceCreateWithData(pngData as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 3)
        #expect(image.height == 3)

        // Verify file-URL entry point extracts the same normalized icon.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vela-icon-test-\(UUID().uuidString).ipa")
        try ipaData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let urlResult = try extractor.extractPrimaryIcon(from: tempURL)
        guard case let .extracted(urlPNG, urlPath, urlWidth, urlHeight) = urlResult else {
            Issue.record("Expected .extracted result from file URL, got \(urlResult)")
            return
        }
        #expect(urlPath == sourcePath)
        #expect(urlWidth == width)
        #expect(urlHeight == height)
        #expect(!CgBIPNGNormalizer.isCgBI(urlPNG))
        #expect(!urlPNG.isEmpty)
    }

    @Test("Returns assetCatalogOnly when only Assets.car exists in the app bundle")
    func assetCatalogOnlyFallback() throws {
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.catalog",
            "CFBundleIcons": [
                "CFBundlePrimaryIcon": [
                    "CFBundleIconName": "AppIcon"
                ]
            ]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let ipaData = ZIPTestFixture.makeArchive(entries: [
            ("Payload/Catalog.app/Info.plist", plistData),
            ("Payload/Catalog.app/Assets.car", Data([0x43, 0x54, 0x41, 0x52, 0x00, 0x01]))
        ])

        let result = try extractor.extractPrimaryIcon(from: ipaData)
        #expect(result == .assetCatalogOnly(primaryIconName: "AppIcon"))
    }

    @Test("Falls back to AppIcon PNG when Info.plist omits CFBundleIcons, and returns notFound when absent")
    func fallbackStemAndNotFound() throws {
        let fallbackPNG = try PNGTestFixture.makeStandardPNG(width: 4, height: 4, rgba: (50, 180, 90, 255))
        let minimalPlist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.example.fallback"],
            format: .xml,
            options: 0
        )

        let fallbackIPA = ZIPTestFixture.makeArchive(entries: [
            ("Payload/Fallback.app/Info.plist", minimalPlist),
            ("Payload/Fallback.app/AppIcon60x60@2x.png", fallbackPNG)
        ])
        let fallbackResult = try extractor.extractPrimaryIcon(from: fallbackIPA)
        guard case let .extracted(_, sourcePath, width, height) = fallbackResult else {
            Issue.record("Expected fallback .extracted result, got \(fallbackResult)")
            return
        }
        #expect(sourcePath == "Payload/Fallback.app/AppIcon60x60@2x.png")
        #expect(width == 4)
        #expect(height == 4)

        let emptyIPA = ZIPTestFixture.makeArchive(entries: [
            ("Payload/Empty.app/Info.plist", minimalPlist)
        ])
        let notFoundResult = try extractor.extractPrimaryIcon(from: emptyIPA)
        #expect(notFoundResult == .notFound)
    }
}

// MARK: - Deterministic Binary Test Fixtures

private enum PNGTestFixture {
    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    struct VerifiedChunk {
        let type: String
        let payload: [UInt8]
    }

    static func makeStandardPNG(
        width: Int,
        height: Int,
        rgba: (UInt8, UInt8, UInt8, UInt8)
    ) throws -> Data {
        let row = Array(repeating: [UInt8]([rgba.2, rgba.1, rgba.0, rgba.3]), count: width).flatMap { $0 }
        let cgbi = try makeCgBIPNG(
            width: width,
            height: height,
            colorType: 6,
            rows: Array(repeating: row, count: height),
            filterTypes: Array(repeating: 0, count: height),
            includeIDOT: false
        )
        return try CgBIPNGNormalizer.normalizePureSwift(cgbi)
    }

    static func makeCgBIPNG(
        width: Int,
        height: Int,
        colorType: UInt8,
        rows: [[UInt8]],
        filterTypes: [UInt8],
        includeIDOT: Bool
    ) throws -> Data {
        let bpp = colorType == 6 ? 4 : 3
        let rowBytes = width * bpp
        var filtered: [UInt8] = []
        filtered.reserveCapacity(height * (rowBytes + 1))

        for y in 0..<height {
            let filterType = filterTypes[y]
            let row = rows[y]
            let prev = y > 0 ? rows[y - 1] : [UInt8](repeating: 0, count: rowBytes)
            filtered.append(filterType)
            for x in 0..<rowBytes {
                let raw = row[x]
                let a: UInt8 = x >= bpp ? row[x - bpp] : 0
                let b: UInt8 = prev[x]
                let c: UInt8 = x >= bpp ? prev[x - bpp] : 0
                switch filterType {
                case 0: filtered.append(raw)
                case 1: filtered.append(raw &- a)
                case 2: filtered.append(raw &- b)
                case 3: filtered.append(raw &- UInt8((Int(a) + Int(b)) >> 1))
                case 4: filtered.append(raw &- paeth(a, b, c))
                default: filtered.append(raw)
                }
            }
        }

        let rawDeflated = try deflateRaw(filtered)
        var ihdr: [UInt8] = []
        appendUInt32BE(UInt32(width), to: &ihdr)
        appendUInt32BE(UInt32(height), to: &ihdr)
        ihdr.append(contentsOf: [8, colorType, 0, 0, 0])

        var chunks: [(String, [UInt8])] = [
            ("CgBI", [0x50, 0x00, 0x20, 0x02]),
            ("IHDR", ihdr)
        ]
        if includeIDOT {
            chunks.append(("iDOT", [UInt8](repeating: 0, count: 28)))
        }
        chunks.append(("IDAT", rawDeflated))
        chunks.append(("IEND", []))
        return makeRawPNG(chunks: chunks)
    }

    static func makeRawPNG(chunks: [(String, [UInt8])]) -> Data {
        var bytes = signature
        for (type, payload) in chunks {
            let typeBytes = Array(type.utf8)
            appendUInt32BE(UInt32(payload.count), to: &bytes)
            bytes.append(contentsOf: typeBytes)
            bytes.append(contentsOf: payload)
            appendUInt32BE(crc32(typeBytes + payload), to: &bytes)
        }
        return Data(bytes)
    }

    static func parseAndVerifyChunks(_ data: Data) throws -> [VerifiedChunk] {
        let bytes = [UInt8](data)
        #expect(Array(bytes.prefix(8)) == signature)
        var offset = 8
        var result: [VerifiedChunk] = []
        while offset < bytes.count {
            let length = Int(readUInt32BE(bytes, at: offset))
            let typeBytes = Array(bytes[(offset + 4)..<(offset + 8)])
            let payload = Array(bytes[(offset + 8)..<(offset + 8 + length)])
            let storedCRC = readUInt32BE(bytes, at: offset + 8 + length)
            let expectedCRC = crc32(typeBytes + payload)
            #expect(storedCRC == expectedCRC)
            let typeName = try #require(String(bytes: typeBytes, encoding: .ascii))
            result.append(VerifiedChunk(type: typeName, payload: payload))
            offset += 12 + length
        }
        return result
    }

    static func deflateRaw(_ input: [UInt8]) throws -> [UInt8] {
        let capacity = input.count + 1024
        var output = [UInt8](repeating: 0, count: capacity)
        let written = output.withUnsafeMutableBufferPointer { dst in
            input.withUnsafeBufferPointer { src in
                guard let dstPtr = dst.baseAddress, let srcPtr = src.baseAddress else { return 0 }
                return compression_encode_buffer(dstPtr, capacity, srcPtr, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        #expect(written > 0)
        return Array(output.prefix(written))
    }

    static func inflateRaw(_ compressed: [UInt8], expectedSize: Int) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: expectedSize + 1)
        let written = output.withUnsafeMutableBufferPointer { dst in
            compressed.withUnsafeBufferPointer { src in
                guard let dstPtr = dst.baseAddress, let srcPtr = src.baseAddress else { return 0 }
                return compression_decode_buffer(dstPtr, expectedSize + 1, srcPtr, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        #expect(written == expectedSize)
        return Array(output.prefix(written))
    }

    static func paeth(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> UInt8 {
        let ia = Int(a), ib = Int(b), ic = Int(c)
        let p = ia + ib - ic
        let pa = abs(p - ia), pb = abs(p - ib), pc = abs(p - ic)
        if pa <= pb && pa <= pc { return a }
        return pb <= pc ? b : c
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (0xEDB8_8320 ^ (crc >> 1)) : (crc >> 1)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var s1: UInt32 = 1
        var s2: UInt32 = 0
        for byte in bytes {
            s1 = (s1 + UInt32(byte)) % 65_521
            s2 = (s2 + s1) % 65_521
        }
        return (s2 << 16) | s1
    }

    static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    static func appendUInt32BE(_ value: UInt32, to bytes: inout [UInt8]) {
        bytes.append(contentsOf: [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ])
    }
}

private enum ZIPTestFixture {
    static func makeArchive(entries: [(path: String, data: Data)]) -> Data {
        var archive: [UInt8] = []
        var centralDir: [UInt8] = []

        for entry in entries {
            let nameBytes = Array(entry.path.utf8)
            let payload = [UInt8](entry.data)
            let crc = PNGTestFixture.crc32(payload)
            let localOffset = UInt32(archive.count)
            let size = UInt32(payload.count)

            // Local File Header (stored method 0)
            appendUInt32LE(0x0403_4B50, to: &archive)
            appendUInt16LE(20, to: &archive)
            appendUInt16LE(0, to: &archive)
            appendUInt16LE(0, to: &archive)
            appendUInt16LE(0, to: &archive)
            appendUInt16LE(0, to: &archive)
            appendUInt32LE(crc, to: &archive)
            appendUInt32LE(size, to: &archive)
            appendUInt32LE(size, to: &archive)
            appendUInt16LE(UInt16(nameBytes.count), to: &archive)
            appendUInt16LE(0, to: &archive)
            archive.append(contentsOf: nameBytes)
            archive.append(contentsOf: payload)

            // Central Directory File Header
            appendUInt32LE(0x0201_4B50, to: &centralDir)
            appendUInt16LE(0x0314, to: &centralDir)
            appendUInt16LE(20, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt32LE(crc, to: &centralDir)
            appendUInt32LE(size, to: &centralDir)
            appendUInt32LE(size, to: &centralDir)
            appendUInt16LE(UInt16(nameBytes.count), to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt32LE(0o100644 << 16, to: &centralDir)
            appendUInt32LE(localOffset, to: &centralDir)
            centralDir.append(contentsOf: nameBytes)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDir.count)
        archive.append(contentsOf: centralDir)

        // End of Central Directory Record
        appendUInt32LE(0x0605_4B50, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(UInt16(entries.count), to: &archive)
        appendUInt16LE(UInt16(entries.count), to: &archive)
        appendUInt32LE(cdSize, to: &archive)
        appendUInt32LE(cdOffset, to: &archive)
        appendUInt16LE(0, to: &archive)

        return Data(archive)
    }

    private static func appendUInt16LE(_ value: UInt16, to bytes: inout [UInt8]) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ value: UInt32, to bytes: inout [UInt8]) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 24) & 0xFF))
    }
}
