import Compression
import Foundation
import Testing
import VelaCore

@Suite("ZIP Streaming & Mach-O Mutation Tests")
struct ZIPStreamingAndMachOMutationTests {

    @Test("CRC-32 and Adler-32 match RFC/IEEE standard test vectors (one-shot and streaming)")
    func checksumVectors() {
        let crcInput = Data("123456789".utf8)
        #expect(StreamingCRC32.checksum(crcInput) == 0xCBF4_3926)
        #expect(VelaCRC32.checksum(crcInput) == 0xCBF4_3926)
        #expect(StreamingCRC32.checksum(Data()) == 0x0000_0000)

        var streamingCRC = StreamingCRC32()
        streamingCRC.update(Data("1234".utf8))
        streamingCRC.update(Data("56789".utf8))
        #expect(streamingCRC.finalize() == 0xCBF4_3926)

        let adlerInput = Data("Wikipedia".utf8)
        #expect(StreamingAdler32.checksum(adlerInput) == 0x11E6_0398)
        #expect(StreamingAdler32.checksum(Data()) == 0x0000_0001)

        var streamingAdler = StreamingAdler32()
        streamingAdler.update(Data("Wiki".utf8))
        streamingAdler.update(Data("pedia".utf8))
        #expect(streamingAdler.finalize() == 0x11E6_0398)
    }

    @Test("ZIPArchiveWriter -> ZIPArchiveReader -> ZIPArchiveExtractor preserves Deflate, Stored PNG, 0o755 mode, and internal symlinks")
    func roundTripWriterReaderExtractor() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-zip-roundtrip-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        let sourceDir = root.appendingPathComponent("src")
        let binDir = sourceDir.appendingPathComponent("bin")
        let fwVersionsA = sourceDir.appendingPathComponent("Frameworks/Demo.framework/Versions/A")
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: fwVersionsA, withIntermediateDirectories: true)

        // Ignored Finder metadata
        try Data([0x00, 0x01]).write(to: sourceDir.appendingPathComponent(".DS_Store"))

        // Compressible text file -> Deflate (method 8)
        let textData = Data(String(repeating: "Vela streaming ZIP64 verification line.\n", count: 64).utf8)
        try textData.write(to: sourceDir.appendingPathComponent("notes.txt"))

        // Already-compressed extension -> Stored (method 0)
        var pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        pngData.append(Data(repeating: 0xAB, count: 512))
        try pngData.write(to: sourceDir.appendingPathComponent("icon.png"))

        // Executable script with 0o755 POSIX permissions
        let scriptURL = binDir.appendingPathComponent("run.sh")
        let scriptData = Data("#!/bin/sh\necho Vela\n".utf8)
        try scriptData.write(to: scriptURL)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: scriptURL.path)

        // Framework binary + internal relative symlinks
        let binaryData = Data("DEMO_BINARY_PAYLOAD".utf8)
        try binaryData.write(to: fwVersionsA.appendingPathComponent("Demo"))
        let currentLink = sourceDir.appendingPathComponent("Frameworks/Demo.framework/Versions/Current")
        try fm.createSymbolicLink(atPath: currentLink.path, withDestinationPath: "A")
        let topLink = sourceDir.appendingPathComponent("Frameworks/Demo.framework/Demo")
        try fm.createSymbolicLink(atPath: topLink.path, withDestinationPath: "Versions/Current/Demo")

        let archiveURL = root.appendingPathComponent("out/Test.ipa")
        let writeSummary = try ZIPArchiveWriter().writeArchive(
            from: sourceDir,
            to: archiveURL,
            rootPrefix: "Payload/Test.app"
        )
        #expect(writeSummary.usedZIP64 == false)
        #expect(writeSummary.entryCount > 0)
        #expect(writeSummary.compressedBytes < writeSummary.uncompressedBytes)

        let reader = try ZIPArchiveReader(fileURL: archiveURL)
        #expect(!reader.entries.contains(where: { $0.path.contains(".DS_Store") }))

        let notesEntry = try #require(reader.entries.first(where: { $0.path == "Payload/Test.app/notes.txt" }))
        #expect(notesEntry.compressionMethod == 8)
        #expect(notesEntry.crc32 == StreamingCRC32.checksum(textData))

        let pngEntry = try #require(reader.entries.first(where: { $0.path == "Payload/Test.app/icon.png" }))
        #expect(pngEntry.compressionMethod == 0)
        #expect(pngEntry.crc32 == StreamingCRC32.checksum(pngData))

        let scriptEntry = try #require(reader.entries.first(where: { $0.path == "Payload/Test.app/bin/run.sh" }))
        #expect((scriptEntry.unixMode & 0o777) == 0o755)

        let symlinkEntry = try #require(reader.entries.first(where: { $0.path == "Payload/Test.app/Frameworks/Demo.framework/Demo" }))
        #expect(symlinkEntry.isSymlink == true)

        var streamedText = Data()
        try reader.streamEntry(notesEntry, chunkSize: 4096) { chunk in
            streamedText.append(chunk)
        }
        #expect(streamedText == textData)

        let extractDir = root.appendingPathComponent("extracted")
        let extractSummary = try ZIPArchiveExtractor().extract(archiveURL: archiveURL, to: extractDir)
        #expect(extractSummary.extractedFileCount == 4)
        #expect(extractSummary.extractedSymlinkCount == 2)

        let appDir = extractDir.appendingPathComponent("Payload/Test.app")
        #expect(try Data(contentsOf: appDir.appendingPathComponent("notes.txt")) == textData)
        #expect(try Data(contentsOf: appDir.appendingPathComponent("icon.png")) == pngData)

        let extractedScript = appDir.appendingPathComponent("bin/run.sh")
        #expect(try Data(contentsOf: extractedScript) == scriptData)
        let extractedScriptAttrs = try fm.attributesOfItem(atPath: extractedScript.path)
        let extractedPerms = (extractedScriptAttrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        #expect((extractedPerms & 0o777) == 0o755)

        let extractedCurrentLink = appDir.appendingPathComponent("Frameworks/Demo.framework/Versions/Current")
        #expect(try fm.destinationOfSymbolicLink(atPath: extractedCurrentLink.path) == "A")
        let extractedTopLink = appDir.appendingPathComponent("Frameworks/Demo.framework/Demo")
        #expect(try fm.destinationOfSymbolicLink(atPath: extractedTopLink.path) == "Versions/Current/Demo")
    }

    @Test("ZIPArchiveReader.streamEntry throws ZIPArchiveError.crcMismatch on corrupted payload")
    func streamEntryDetectsCRCMismatch() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-zip-crc-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let payload = Data("integrity-check".utf8)
        let wrongCRC = StreamingCRC32.checksum(payload) ^ 0x0000_0001
        let zipData = makeSyntheticZIP(entries: [
            SyntheticZIPEntry(
                name: "Payload/App.app/data.bin",
                method: 0,
                payload: payload,
                declaredUncompressedSize: UInt32(payload.count),
                crc32: wrongCRC,
                externalAttributes: UInt32(0o100644) << 16
            ),
        ])
        let zipURL = root.appendingPathComponent("badcrc.zip")
        try zipData.write(to: zipURL)

        let reader = try ZIPArchiveReader(fileURL: zipURL)
        let entry = try #require(reader.entries.first)
        do {
            try reader.streamEntry(entry) { _ in }
            Issue.record("Expected ZIPArchiveError.crcMismatch")
        } catch let error as ZIPArchiveError {
            #expect(error == .crcMismatch(
                path: entry.path,
                expected: wrongCRC,
                actual: StreamingCRC32.checksum(payload)
            ))
        }
    }

    @Test("ZIPArchiveExtractor rejects path traversal, symlink escape, and decoded zip-bomb")
    func extractorSecurityDefenses() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vela-zip-sec-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        // 1. Path traversal: ../evil
        let traversalPayload = Data("evil".utf8)
        let traversalZIP = root.appendingPathComponent("traversal.zip")
        try makeSyntheticZIP(entries: [
            SyntheticZIPEntry(
                name: "../evil",
                method: 0,
                payload: traversalPayload,
                declaredUncompressedSize: UInt32(traversalPayload.count),
                crc32: StreamingCRC32.checksum(traversalPayload),
                externalAttributes: UInt32(0o100644) << 16
            ),
        ]).write(to: traversalZIP)

        let traversalOut = root.appendingPathComponent("out_traversal")
        do {
            _ = try ZIPArchiveExtractor().extract(archiveURL: traversalZIP, to: traversalOut)
            Issue.record("Expected path traversal to be rejected")
        } catch let error as VelaError {
            #expect(error.category == .archiveUnsafe)
            #expect(error.technicalCode == "SAFE_PATH_TRAVERSAL")
        }
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("evil").path))

        // 2. Symlink escape: ../../etc/passwd
        let escapeTarget = Data("../../etc/passwd".utf8)
        let symlinkZIP = root.appendingPathComponent("symlink_escape.zip")
        try makeSyntheticZIP(entries: [
            SyntheticZIPEntry(
                name: "Payload/escape",
                method: 0,
                payload: escapeTarget,
                declaredUncompressedSize: UInt32(escapeTarget.count),
                crc32: StreamingCRC32.checksum(escapeTarget),
                externalAttributes: UInt32(0o120755) << 16
            ),
        ]).write(to: symlinkZIP)

        let symlinkOut = root.appendingPathComponent("out_symlink")
        do {
            _ = try ZIPArchiveExtractor().extract(archiveURL: symlinkZIP, to: symlinkOut)
            Issue.record("Expected escaping symlink to be rejected")
        } catch let error as VelaError {
            #expect(error.category == .archiveUnsafe)
            #expect(error.technicalCode == "SAFE_PATH_SYMLINK_ESCAPE")
        }
        #expect(!fm.fileExists(atPath: symlinkOut.appendingPathComponent("Payload/escape").path))

        // 3. Decoded zip-bomb with lying small declared size exceeding policy.maxUncompressedTotalBytes
        let expandedZeros = Data(repeating: 0, count: 128 * 1024)
        let deflatedBomb = try rawDeflate(expandedZeros)
        #expect(deflatedBomb.count < 2048)

        let bombZIP = root.appendingPathComponent("bomb.zip")
        try makeSyntheticZIP(entries: [
            SyntheticZIPEntry(
                name: "Payload/App.app/bomb.bin",
                method: 8,
                payload: deflatedBomb,
                declaredUncompressedSize: 64, // Lies to bypass naive header-only validation
                crc32: StreamingCRC32.checksum(expandedZeros),
                externalAttributes: UInt32(0o100644) << 16
            ),
        ]).write(to: bombZIP)

        let bombOut = root.appendingPathComponent("out_bomb")
        let strictPolicy = ArchiveValidationPolicy(
            maxUncompressedTotalBytes: 32_768,
            maxSingleEntryBytes: 256_000
        )
        do {
            _ = try ZIPArchiveExtractor().extract(archiveURL: bombZIP, to: bombOut, policy: strictPolicy)
            Issue.record("Expected decoded zip-bomb to be rejected during streaming")
        } catch let error as VelaError {
            #expect(error.category == .archiveUnsafe)
            #expect(error.technicalCode == "ZIP_TOTAL_SIZE_EXCEEDED")
        }
        #expect(!fm.fileExists(atPath: bombOut.path))
    }

    @Test("MachOHeaderInspector populates mutation metadata for 64-bit thin and FAT32 Mach-O")
    func machOMutationMetadataInspection() throws {
        let thinBinary = makeSyntheticArm64MachO()
        let thinSummary = try MachOHeaderInspector.inspect(thinBinary)
        #expect(thinSummary.isUniversalFat == false)
        #expect(thinSummary.hasCodeSignature == true)

        let slice = try #require(thinSummary.slices.first)
        #expect(slice.architectureName == "arm64")
        #expect(slice.is64Bit == true)
        #expect(slice.isLittleEndian == true)
        #expect(slice.fileType == 2)
        #expect(slice.headerSize == 32)
        #expect(slice.loadCommandCount == 3)
        #expect(slice.sizeOfLoadCommands == 240)
        #expect(slice.textSegmentFileOffset == 0)
        #expect(slice.textSegmentFileSize == 0x4000)
        #expect(slice.linkeditCommandOffset == 184)
        #expect(slice.linkeditFileOffset == 0x4000)
        #expect(slice.linkeditFileSize == 0x2000)
        #expect(slice.linkeditVMSize == 0x8000)
        #expect(slice.codeSignatureCommandOffset == 256)
        #expect(slice.codeSignatureOffset == 0x5000)
        #expect(slice.codeSignatureSize == 0x1000)
        #expect(slice.firstSectionFileOffset == 0x1000)
        #expect(slice.fatAlign == 14)

        // Wrap in a FAT32 container at offset 0x4000 with align = 12 to verify relative offsets + fatAlign
        let fatSliceOffset: UInt32 = 0x4000
        var fat = Data()
        appendBE32(0xCAFEBABE, to: &fat)
        appendBE32(1, to: &fat)
        appendBE32(0x0100_000C, to: &fat)
        appendBE32(0, to: &fat)
        appendBE32(fatSliceOffset, to: &fat)
        appendBE32(UInt32(thinBinary.count), to: &fat)
        appendBE32(12, to: &fat)
        fat.append(Data(count: Int(fatSliceOffset) - fat.count))
        fat.append(thinBinary)

        let fatSummary = try MachOHeaderInspector.inspect(fat)
        #expect(fatSummary.isUniversalFat == true)
        let fatSlice = try #require(fatSummary.slices.first)
        #expect(fatSlice.sliceOffset == UInt64(fatSliceOffset))
        #expect(fatSlice.fatAlign == 12)
        #expect(fatSlice.linkeditCommandOffset == 184)
        #expect(fatSlice.codeSignatureCommandOffset == 256)
        #expect(fatSlice.firstSectionFileOffset == 0x1000)
    }

    // MARK: - Synthetic Test Helpers

    private struct SyntheticZIPEntry {
        let name: String
        let method: UInt16
        let payload: Data
        let declaredUncompressedSize: UInt32
        let crc32: UInt32
        let externalAttributes: UInt32
    }

    private func makeSyntheticZIP(entries: [SyntheticZIPEntry]) -> Data {
        var archive = Data()
        var cd = Data()

        for entry in entries {
            let localOffset = UInt32(archive.count)
            let nameBytes = Data(entry.name.utf8)

            appendLE32(0x04034b50, to: &archive)
            appendLE16(20, to: &archive)
            appendLE16(0x0800, to: &archive)
            appendLE16(entry.method, to: &archive)
            appendLE16(0, to: &archive)
            appendLE16(0x0021, to: &archive)
            appendLE32(entry.crc32, to: &archive)
            appendLE32(UInt32(entry.payload.count), to: &archive)
            appendLE32(entry.declaredUncompressedSize, to: &archive)
            appendLE16(UInt16(nameBytes.count), to: &archive)
            appendLE16(0, to: &archive)
            archive.append(nameBytes)
            archive.append(entry.payload)

            appendLE32(0x02014b50, to: &cd)
            appendLE16((3 << 8) | 20, to: &cd)
            appendLE16(20, to: &cd)
            appendLE16(0x0800, to: &cd)
            appendLE16(entry.method, to: &cd)
            appendLE16(0, to: &cd)
            appendLE16(0x0021, to: &cd)
            appendLE32(entry.crc32, to: &cd)
            appendLE32(UInt32(entry.payload.count), to: &cd)
            appendLE32(entry.declaredUncompressedSize, to: &cd)
            appendLE16(UInt16(nameBytes.count), to: &cd)
            appendLE16(0, to: &cd)
            appendLE16(0, to: &cd)
            appendLE16(0, to: &cd)
            appendLE16(0, to: &cd)
            appendLE32(entry.externalAttributes, to: &cd)
            appendLE32(localOffset, to: &cd)
            cd.append(nameBytes)
        }

        let cdOffset = UInt32(archive.count)
        archive.append(cd)
        appendLE32(0x06054b50, to: &archive)
        appendLE16(0, to: &archive)
        appendLE16(0, to: &archive)
        appendLE16(UInt16(entries.count), to: &archive)
        appendLE16(UInt16(entries.count), to: &archive)
        appendLE32(UInt32(cd.count), to: &archive)
        appendLE32(cdOffset, to: &archive)
        appendLE16(0, to: &archive)
        return archive
    }

    private func rawDeflate(_ input: Data) throws -> Data {
        let capacity = max(64, input.count)
        var out = Data(count: capacity)
        let encodedCount: Int = out.withUnsafeMutableBytes { dstRaw in
            input.withUnsafeBytes { srcRaw in
                guard let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress,
                      let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dstPtr, capacity, srcPtr, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        try #require(encodedCount > 0)
        return Data(out.prefix(encodedCount))
    }

    private func makeSyntheticArm64MachO() -> Data {
        var bin = Data()
        // mach_header_64 (32 bytes)
        appendLE32(0xFEEDFACF, to: &bin) // MH_MAGIC_64
        appendLE32(0x0100_000C, to: &bin) // CPU_TYPE_ARM64
        appendLE32(0, to: &bin) // CPU_SUBTYPE_ARM64_ALL
        appendLE32(2, to: &bin) // MH_EXECUTE
        appendLE32(3, to: &bin) // ncmds
        appendLE32(240, to: &bin) // sizeofcmds (152 + 72 + 16)
        appendLE32(0x0020_0085, to: &bin) // flags
        appendLE32(0, to: &bin) // reserved

        // LC_SEGMENT_64 __TEXT at offset 32 (72 + 80 = 152 bytes)
        appendLE32(0x19, to: &bin)
        appendLE32(152, to: &bin)
        appendFixed16("__TEXT", to: &bin)
        appendLE64(0x1_0000_0000, to: &bin) // vmaddr
        appendLE64(0x4000, to: &bin) // vmsize
        appendLE64(0, to: &bin) // fileoff
        appendLE64(0x4000, to: &bin) // filesize
        appendLE32(5, to: &bin) // maxprot
        appendLE32(5, to: &bin) // initprot
        appendLE32(1, to: &bin) // nsects
        appendLE32(0, to: &bin) // flags

        // section_64 __text (80 bytes)
        appendFixed16("__text", to: &bin)
        appendFixed16("__TEXT", to: &bin)
        appendLE64(0x1_0000_1000, to: &bin) // addr
        appendLE64(0x100, to: &bin) // size
        appendLE32(0x1000, to: &bin) // offset (firstSectionFileOffset)
        appendLE32(2, to: &bin) // align
        appendLE32(0, to: &bin) // reloff
        appendLE32(0, to: &bin) // nreloc
        appendLE32(0x8000_0400, to: &bin) // flags
        appendLE32(0, to: &bin) // reserved1
        appendLE32(0, to: &bin) // reserved2
        appendLE32(0, to: &bin) // reserved3

        // LC_SEGMENT_64 __LINKEDIT at offset 184 (72 bytes)
        appendLE32(0x19, to: &bin)
        appendLE32(72, to: &bin)
        appendFixed16("__LINKEDIT", to: &bin)
        appendLE64(0x1_0000_4000, to: &bin) // vmaddr
        appendLE64(0x8000, to: &bin) // vmsize
        appendLE64(0x4000, to: &bin) // fileoff
        appendLE64(0x2000, to: &bin) // filesize
        appendLE32(1, to: &bin) // maxprot
        appendLE32(1, to: &bin) // initprot
        appendLE32(0, to: &bin) // nsects
        appendLE32(0, to: &bin) // flags

        // LC_CODE_SIGNATURE at offset 256 (16 bytes)
        appendLE32(0x1D, to: &bin)
        appendLE32(16, to: &bin)
        appendLE32(0x5000, to: &bin) // dataoff
        appendLE32(0x1000, to: &bin) // datasize

        if bin.count < 0x6000 {
            bin.append(Data(count: 0x6000 - bin.count))
        }
        return bin
    }

    private func appendFixed16(_ text: String, to data: inout Data) {
        var bytes = Array(text.utf8.prefix(16))
        while bytes.count < 16 { bytes.append(0) }
        data.append(contentsOf: bytes)
    }

    private func appendLE16(_ v: UInt16, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendLE32(_ v: UInt32, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendLE64(_ v: UInt64, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendBE32(_ v: UInt32, to data: inout Data) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }
}
