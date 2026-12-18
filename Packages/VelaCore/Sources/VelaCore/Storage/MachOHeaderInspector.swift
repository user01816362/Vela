import Foundation

/// Bounds-checked pure-Swift Mach-O header inspector supporting thin 32/64-bit,
/// FAT32, and FAT64 universal binaries while rejecting Java `.class` files (`0xCAFEBABE`).
public enum MachOHeaderInspector: Sendable {
    private static let magicThin32BE: UInt32 = 0xFEEDFACE
    private static let magicThin32LE: UInt32 = 0xCEFAEDFE
    private static let magicThin64BE: UInt32 = 0xFEEDFACF
    private static let magicThin64LE: UInt32 = 0xCFFAEDFE
    private static let magicFat32BE: UInt32 = 0xCAFEBABE
    private static let magicFat32LE: UInt32 = 0xBEBAFECA
    private static let magicFat64BE: UInt32 = 0xCAFEBABF
    private static let magicFat64LE: UInt32 = 0xBFBAFECA

    private static let lcSegment: UInt32 = 0x1
    private static let lcSegment64: UInt32 = 0x19
    private static let lcCodeSignature: UInt32 = 0x1D
    private static let lcEncryptionInfo: UInt32 = 0x21
    private static let lcVersionMinIPhoneOS: UInt32 = 0x25
    private static let lcEncryptionInfo64: UInt32 = 0x2C
    private static let lcBuildVersion: UInt32 = 0x32

    private static let maxFatArchitectures: UInt32 = 32
    private static let maxLoadCommands: UInt32 = 4096

    public static func inspect(_ data: Data) throws -> MachOInspectionSummary {
        let reader = SafeDataReader(data: data)
        guard let magicBE = reader.readUInt32BE(at: 0) else {
            throw fail("Executable binary is truncated or empty.", "MACHO_TRUNCATED")
        }

        switch magicBE {
        case magicThin32BE, magicThin32LE, magicThin64BE, magicThin64LE:
            let slice = try parseThinSlice(in: reader, sliceOffset: 0, sliceSize: UInt64(reader.count))
            return makeSummary(isUniversalFat: false, slices: [slice])

        case magicFat32BE, magicFat32LE:
            let slices = try parseFat32(in: reader, isBigEndian: magicBE == magicFat32BE)
            return makeSummary(isUniversalFat: true, slices: slices)

        case magicFat64BE, magicFat64LE:
            let slices = try parseFat64(in: reader, isBigEndian: magicBE == magicFat64BE)
            return makeSummary(isUniversalFat: true, slices: slices)

        default:
            throw fail("File is not a valid Mach-O executable.", "MACHO_INVALID_MAGIC")
        }
    }

    private static func makeSummary(isUniversalFat: Bool, slices: [MachOSliceDescriptor]) -> MachOInspectionSummary {
        MachOInspectionSummary(
            isUniversalFat: isUniversalFat,
            slices: slices,
            architectures: slices.map(\.architectureName),
            isFairPlayEncrypted: slices.contains(where: \.isFairPlayEncrypted),
            hasCodeSignature: slices.contains(where: { $0.codeSignatureOffset != nil }),
            minimumOSVersion: slices.compactMap(\.minimumOSVersion).first
        )
    }

    private static func parseFat32(in reader: SafeDataReader, isBigEndian: Bool) throws -> [MachOSliceDescriptor] {
        guard let archCount = readUInt32(reader, at: 4, bigEndian: isBigEndian) else {
            throw fail("Universal binary header is truncated.", "MACHO_FAT_TRUNCATED")
        }
        // Java class files share 0xCAFEBABE magic; their bytes 4..7 hold (minor << 16) | major (>= 45).
        guard archCount >= 1 && archCount <= maxFatArchitectures else {
            throw fail(
                "Binary header is not a valid universal Mach-O (rejected Java class or malformed FAT header).",
                "MACHO_FAT_INVALID_ARCH_COUNT"
            )
        }

        var slices: [MachOSliceDescriptor] = []
        slices.reserveCapacity(Int(archCount))
        for index in 0..<Int(archCount) {
            let entryOffset = 8 + index * 20
            guard let sliceOffset = readUInt32(reader, at: entryOffset + 8, bigEndian: isBigEndian),
                  let sliceSize = readUInt32(reader, at: entryOffset + 12, bigEndian: isBigEndian),
                  let align = readUInt32(reader, at: entryOffset + 16, bigEndian: isBigEndian) else {
                throw fail("Universal Mach-O architecture table is truncated.", "MACHO_FAT_ENTRY_TRUNCATED")
            }
            slices.append(try parseThinSlice(in: reader, sliceOffset: UInt64(sliceOffset), sliceSize: UInt64(sliceSize), fatAlign: align))
        }
        return slices
    }

    private static func parseFat64(in reader: SafeDataReader, isBigEndian: Bool) throws -> [MachOSliceDescriptor] {
        guard let archCount = readUInt32(reader, at: 4, bigEndian: isBigEndian),
              archCount >= 1 && archCount <= maxFatArchitectures else {
            throw fail("FAT64 Mach-O architecture count is invalid.", "MACHO_FAT64_INVALID_ARCH_COUNT")
        }

        var slices: [MachOSliceDescriptor] = []
        slices.reserveCapacity(Int(archCount))
        for index in 0..<Int(archCount) {
            let entryOffset = 8 + index * 32
            guard let sliceOffset = readUInt64(reader, at: entryOffset + 8, bigEndian: isBigEndian),
                  let sliceSize = readUInt64(reader, at: entryOffset + 16, bigEndian: isBigEndian),
                  let align = readUInt32(reader, at: entryOffset + 24, bigEndian: isBigEndian) else {
                throw fail("FAT64 Mach-O architecture table is truncated.", "MACHO_FAT64_ENTRY_TRUNCATED")
            }
            slices.append(try parseThinSlice(in: reader, sliceOffset: sliceOffset, sliceSize: sliceSize, fatAlign: align))
        }
        return slices
    }

    private static func parseThinSlice(
        in reader: SafeDataReader,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        fatAlign: UInt32 = 14
    ) throws -> MachOSliceDescriptor {
        guard sliceOffset <= UInt64(Int.max), sliceSize <= UInt64(Int.max) else {
            throw fail("Mach-O slice bounds overflow.", "MACHO_SLICE_OVERFLOW")
        }

        let base = Int(sliceOffset)
        let length = Int(sliceSize)
        let (sliceEnd, overflow) = base.addingReportingOverflow(length)
        guard !overflow, base >= 0, length >= 28, sliceEnd <= reader.count else {
            throw fail("Mach-O slice falls outside file bounds.", "MACHO_SLICE_OUT_OF_BOUNDS")
        }
        guard let magicBE = reader.readUInt32BE(at: base) else {
            throw fail("Mach-O slice magic is unreadable.", "MACHO_SLICE_MAGIC_UNREADABLE")
        }

        let is64Bit: Bool
        let isBigEndian: Bool
        switch magicBE {
        case magicThin64LE: is64Bit = true; isBigEndian = false
        case magicThin64BE: is64Bit = true; isBigEndian = true
        case magicThin32LE: is64Bit = false; isBigEndian = false
        case magicThin32BE: is64Bit = false; isBigEndian = true
        default: throw fail("Slice inside universal binary is not a valid thin Mach-O.", "MACHO_SLICE_INVALID_MAGIC")
        }

        let headerSize = is64Bit ? 32 : 28
        guard length >= headerSize,
              let cpuType = readUInt32(reader, at: base + 4, bigEndian: isBigEndian),
              let cpuSubtype = readUInt32(reader, at: base + 8, bigEndian: isBigEndian),
              let fileType = readUInt32(reader, at: base + 12, bigEndian: isBigEndian),
              let ncmds = readUInt32(reader, at: base + 16, bigEndian: isBigEndian),
              let sizeofcmds = readUInt32(reader, at: base + 20, bigEndian: isBigEndian) else {
            throw fail("Mach-O header is truncated.", "MACHO_HEADER_TRUNCATED")
        }
        guard ncmds <= maxLoadCommands else {
            throw fail("Mach-O contains an excessive number of load commands.", "MACHO_EXCESSIVE_LOAD_COMMANDS")
        }

        let (commandsEnd, cmdOverflow) = (base + headerSize).addingReportingOverflow(Int(sizeofcmds))
        guard !cmdOverflow, commandsEnd <= sliceEnd else {
            throw fail("Mach-O load commands extend beyond slice bounds.", "MACHO_LOAD_COMMANDS_OUT_OF_BOUNDS")
        }

        var cursor = base + headerSize
        var isEncrypted = false
        var codeSigOffset: UInt32?
        var codeSigSize: UInt32?
        var codeSigCommandOffset: UInt64?
        var minOSVersion: String?
        var textFileOffset: UInt64 = 0
        var textFileSize: UInt64 = 0
        var linkeditCmdOffset: UInt64?
        var linkeditFileOffset: UInt64 = 0
        var linkeditFileSize: UInt64 = 0
        var linkeditVMSize: UInt64 = 0
        var firstSectionOffset: UInt64?

        for _ in 0..<ncmds {
            guard cursor + 8 <= commandsEnd,
                  let cmd = readUInt32(reader, at: cursor, bigEndian: isBigEndian),
                  let cmdsize = readUInt32(reader, at: cursor + 4, bigEndian: isBigEndian),
                  cmdsize >= 8 else {
                throw fail("Mach-O load command is malformed.", "MACHO_MALFORMED_LOAD_COMMAND")
            }
            let (nextCursor, nextOverflow) = cursor.addingReportingOverflow(Int(cmdsize))
            guard !nextOverflow, nextCursor <= commandsEnd else {
                throw fail("Mach-O load command size exceeds header boundary.", "MACHO_LOAD_COMMAND_OVERFLOW")
            }

            if cmd == lcSegment || cmd == lcSegment64 {
                let seg = try parseSegment(in: reader, cursor: cursor, cmdsize: Int(cmdsize), is64: cmd == lcSegment64, isBigEndian: isBigEndian)
                if seg.name == "__TEXT" {
                    textFileOffset = seg.fileOffset
                    textFileSize = seg.fileSize
                } else if seg.name == "__LINKEDIT" {
                    linkeditCmdOffset = UInt64(cursor - base)
                    linkeditFileOffset = seg.fileOffset
                    linkeditFileSize = seg.fileSize
                    linkeditVMSize = seg.vmSize
                }
                if let minSec = seg.minSectionOffset {
                    firstSectionOffset = firstSectionOffset.map { min($0, minSec) } ?? minSec
                }
            } else if cmd == lcEncryptionInfo || cmd == lcEncryptionInfo64 {
                if cmdsize >= 20, let cryptID = readUInt32(reader, at: cursor + 16, bigEndian: isBigEndian), cryptID != 0 {
                    isEncrypted = true
                }
            } else if cmd == lcCodeSignature {
                if cmdsize >= 16,
                   let dataOff = readUInt32(reader, at: cursor + 8, bigEndian: isBigEndian),
                   let dataSize = readUInt32(reader, at: cursor + 12, bigEndian: isBigEndian) {
                    codeSigCommandOffset = UInt64(cursor - base)
                    codeSigOffset = dataOff
                    codeSigSize = dataSize
                }
            } else if cmd == lcBuildVersion && minOSVersion == nil {
                if cmdsize >= 16, let packed = readUInt32(reader, at: cursor + 12, bigEndian: isBigEndian) {
                    minOSVersion = decodePackedVersion(packed)
                }
            } else if cmd == lcVersionMinIPhoneOS && minOSVersion == nil {
                if cmdsize >= 12, let packed = readUInt32(reader, at: cursor + 8, bigEndian: isBigEndian) {
                    minOSVersion = decodePackedVersion(packed)
                }
            }
            cursor = nextCursor
        }

        return MachOSliceDescriptor(
            cpuType: cpuType, cpuSubtype: cpuSubtype,
            architectureName: architectureName(cpuType: cpuType, cpuSubtype: cpuSubtype),
            sliceOffset: sliceOffset, sliceSize: sliceSize,
            is64Bit: is64Bit, isLittleEndian: !isBigEndian, isFairPlayEncrypted: isEncrypted,
            codeSignatureOffset: codeSigOffset, codeSignatureSize: codeSigSize,
            minimumOSVersion: minOSVersion, fileType: fileType,
            headerSize: UInt32(headerSize), loadCommandCount: ncmds, sizeOfLoadCommands: sizeofcmds,
            codeSignatureCommandOffset: codeSigCommandOffset,
            textSegmentFileOffset: textFileOffset, textSegmentFileSize: textFileSize,
            linkeditCommandOffset: linkeditCmdOffset, linkeditFileOffset: linkeditFileOffset,
            linkeditFileSize: linkeditFileSize, linkeditVMSize: linkeditVMSize,
            firstSectionFileOffset: firstSectionOffset, fatAlign: fatAlign
        )
    }

    private struct ParsedSegment {
        let name: String
        let vmSize: UInt64
        let fileOffset: UInt64
        let fileSize: UInt64
        let minSectionOffset: UInt64?
    }

    private static func parseSegment(
        in reader: SafeDataReader,
        cursor: Int,
        cmdsize: Int,
        is64: Bool,
        isBigEndian: Bool
    ) throws -> ParsedSegment {
        let fixedSize = is64 ? 72 : 56
        let sectionStride = is64 ? 80 : 68
        let sectionOffsetField = is64 ? 48 : 40
        guard cmdsize >= fixedSize else {
            throw fail("Mach-O segment command is truncated.", "MACHO_MALFORMED_SEGMENT")
        }

        let name = readFixedName(in: reader, at: cursor + 8, maxLength: 16)
        let vmSize: UInt64
        let fileOff: UInt64
        let fileSize: UInt64
        let nsects: UInt32
        if is64 {
            guard let vm = readUInt64(reader, at: cursor + 32, bigEndian: isBigEndian),
                  let fo = readUInt64(reader, at: cursor + 40, bigEndian: isBigEndian),
                  let fs = readUInt64(reader, at: cursor + 48, bigEndian: isBigEndian),
                  let ns = readUInt32(reader, at: cursor + 64, bigEndian: isBigEndian) else {
                throw fail("Mach-O 64-bit segment command is truncated.", "MACHO_MALFORMED_SEGMENT")
            }
            vmSize = vm; fileOff = fo; fileSize = fs; nsects = ns
        } else {
            guard let vm = readUInt32(reader, at: cursor + 28, bigEndian: isBigEndian),
                  let fo = readUInt32(reader, at: cursor + 32, bigEndian: isBigEndian),
                  let fs = readUInt32(reader, at: cursor + 36, bigEndian: isBigEndian),
                  let ns = readUInt32(reader, at: cursor + 48, bigEndian: isBigEndian) else {
                throw fail("Mach-O 32-bit segment command is truncated.", "MACHO_MALFORMED_SEGMENT")
            }
            vmSize = UInt64(vm); fileOff = UInt64(fo); fileSize = UInt64(fs); nsects = ns
        }

        let maxPossible = (cmdsize - fixedSize) / sectionStride
        guard UInt64(nsects) <= UInt64(maxPossible) else {
            throw fail("Mach-O segment section count exceeds load command size.", "MACHO_MALFORMED_SEGMENT")
        }

        var minSectionOffset: UInt64?
        for idx in 0..<Int(nsects) {
            let secBase = cursor + fixedSize + idx * sectionStride
            if let secOff = readUInt32(reader, at: secBase + sectionOffsetField, bigEndian: isBigEndian), secOff > 0 {
                let off64 = UInt64(secOff)
                minSectionOffset = minSectionOffset.map { min($0, off64) } ?? off64
            }
        }
        return ParsedSegment(name: name, vmSize: vmSize, fileOffset: fileOff, fileSize: fileSize, minSectionOffset: minSectionOffset)
    }

    private static func readFixedName(in reader: SafeDataReader, at offset: Int, maxLength: Int) -> String {
        guard let raw = reader.slice(at: offset, length: maxLength) else { return "" }
        let endIndex = raw.firstIndex(of: 0) ?? raw.endIndex
        return String(decoding: raw[raw.startIndex..<endIndex], as: UTF8.self)
    }

    private static func readUInt32(_ reader: SafeDataReader, at offset: Int, bigEndian: Bool) -> UInt32? {
        bigEndian ? reader.readUInt32BE(at: offset) : reader.readUInt32LE(at: offset)
    }

    private static func readUInt64(_ reader: SafeDataReader, at offset: Int, bigEndian: Bool) -> UInt64? {
        bigEndian ? reader.readUInt64BE(at: offset) : reader.readUInt64LE(at: offset)
    }

    private static func decodePackedVersion(_ packed: UInt32) -> String {
        let major = (packed >> 16) & 0xFFFF
        let minor = (packed >> 8) & 0xFF
        let patch = packed & 0xFF
        return patch == 0 ? "\(major).\(minor)" : "\(major).\(minor).\(patch)"
    }

    private static func architectureName(cpuType: UInt32, cpuSubtype: UInt32) -> String {
        let maskedSubtype = cpuSubtype & 0x00FF_FFFF
        switch cpuType {
        case 0x0100_000C: return maskedSubtype == 2 ? "arm64e" : "arm64"
        case 0x0200_000C: return "arm64_32"
        case 0x0000_000C: return "armv7"
        case 0x0100_0007: return "x86_64"
        case 0x0000_0007: return "i386"
        default: return String(format: "cpu_0x%x", cpuType)
        }
    }

    private static func fail(_ summary: String, _ code: String) -> VelaError {
        VelaError.archiveUnsafe(stage: "macho_inspection", summary: summary, code: code)
    }
}
