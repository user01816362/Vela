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
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "Executable binary is truncated or empty.",
                code: "MACHO_TRUNCATED"
            )
        }

        switch magicBE {
        case magicThin32BE, magicThin32LE, magicThin64BE, magicThin64LE:
            let slice = try parseThinSlice(
                in: reader,
                sliceOffset: 0,
                sliceSize: UInt64(reader.count)
            )
            return makeSummary(isUniversalFat: false, slices: [slice])

        case magicFat32BE, magicFat32LE:
            let isBigEndian = (magicBE == magicFat32BE)
            let slices = try parseFat32(in: reader, isBigEndian: isBigEndian)
            return makeSummary(isUniversalFat: true, slices: slices)

        case magicFat64BE, magicFat64LE:
            let isBigEndian = (magicBE == magicFat64BE)
            let slices = try parseFat64(in: reader, isBigEndian: isBigEndian)
            return makeSummary(isUniversalFat: true, slices: slices)

        default:
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "File is not a valid Mach-O executable.",
                code: "MACHO_INVALID_MAGIC"
            )
        }
    }

    private static func makeSummary(
        isUniversalFat: Bool,
        slices: [MachOSliceDescriptor]
    ) -> MachOInspectionSummary {
        MachOInspectionSummary(
            isUniversalFat: isUniversalFat,
            slices: slices,
            architectures: slices.map(\.architectureName),
            isFairPlayEncrypted: slices.contains(where: \.isFairPlayEncrypted),
            hasCodeSignature: slices.contains(where: { $0.codeSignatureOffset != nil }),
            minimumOSVersion: slices.compactMap(\.minimumOSVersion).first
        )
    }

    private static func parseFat32(
        in reader: SafeDataReader,
        isBigEndian: Bool
    ) throws -> [MachOSliceDescriptor] {
        guard let archCount = readUInt32(reader, at: 4, bigEndian: isBigEndian) else {
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "Universal binary header is truncated.",
                code: "MACHO_FAT_TRUNCATED"
            )
        }

        // Java class files share 0xCAFEBABE magic; their bytes 4..7 hold (minor << 16) | major (>= 45).
        guard archCount >= 1 && archCount <= maxFatArchitectures else {
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "Binary header is not a valid universal Mach-O (rejected Java class or malformed FAT header).",
                code: "MACHO_FAT_INVALID_ARCH_COUNT"
            )
        }

        var slices: [MachOSliceDescriptor] = []
        slices.reserveCapacity(Int(archCount))
        for index in 0..<Int(archCount) {
            let entryOffset = 8 + index * 20
            guard let sliceOffset = readUInt32(reader, at: entryOffset + 8, bigEndian: isBigEndian),
                  let sliceSize = readUInt32(reader, at: entryOffset + 12, bigEndian: isBigEndian) else {
                throw VelaError.archiveUnsafe(
                    stage: "macho_inspection",
                    summary: "Universal Mach-O architecture table is truncated.",
                    code: "MACHO_FAT_ENTRY_TRUNCATED"
                )
            }
            let slice = try parseThinSlice(
                in: reader,
                sliceOffset: UInt64(sliceOffset),
                sliceSize: UInt64(sliceSize)
            )
            slices.append(slice)
        }
        return slices
    }

    private static func parseFat64(
        in reader: SafeDataReader,
        isBigEndian: Bool
    ) throws -> [MachOSliceDescriptor] {
        guard let archCount = readUInt32(reader, at: 4, bigEndian: isBigEndian),
              archCount >= 1 && archCount <= maxFatArchitectures else {
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "FAT64 Mach-O architecture count is invalid.",
                code: "MACHO_FAT64_INVALID_ARCH_COUNT"
            )
        }

        var slices: [MachOSliceDescriptor] = []
        slices.reserveCapacity(Int(archCount))
        for index in 0..<Int(archCount) {
            let entryOffset = 8 + index * 32
            guard let sliceOffset = readUInt64(reader, at: entryOffset + 8, bigEndian: isBigEndian),
                  let sliceSize = readUInt64(reader, at: entryOffset + 16, bigEndian: isBigEndian) else {
                throw VelaError.archiveUnsafe(
                    stage: "macho_inspection",
                    summary: "FAT64 Mach-O architecture table is truncated.",
                    code: "MACHO_FAT64_ENTRY_TRUNCATED"
                )
            }
            let slice = try parseThinSlice(
                in: reader,
                sliceOffset: sliceOffset,
                sliceSize: sliceSize
            )
            slices.append(slice)
        }
        return slices
    }

    private static func parseThinSlice(
        in reader: SafeDataReader,
        sliceOffset: UInt64,
        sliceSize: UInt64
    ) throws -> MachOSliceDescriptor {
        guard sliceOffset <= UInt64(Int.max),
              sliceSize <= UInt64(Int.max) else {
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "Mach-O slice bounds overflow.",
                code: "MACHO_SLICE_OVERFLOW"
            )
        }

        let base = Int(sliceOffset)
        let length = Int(sliceSize)
        let (sliceEnd, overflow) = base.addingReportingOverflow(length)
        guard !overflow, base >= 0, length >= 28, sliceEnd <= reader.count else {
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "Mach-O slice falls outside file bounds.",
                code: "MACHO_SLICE_OUT_OF_BOUNDS"
            )
        }

        guard let magicBE = reader.readUInt32BE(at: base) else {
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "Mach-O slice magic is unreadable.",
                code: "MACHO_SLICE_MAGIC_UNREADABLE"
            )
        }

        let is64Bit: Bool
        let isBigEndian: Bool
        switch magicBE {
        case magicThin64LE:
            is64Bit = true
            isBigEndian = false
        case magicThin64BE:
            is64Bit = true
            isBigEndian = true
        case magicThin32LE:
            is64Bit = false
            isBigEndian = false
        case magicThin32BE:
            is64Bit = false
            isBigEndian = true
        default:
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "Slice inside universal binary is not a valid thin Mach-O.",
                code: "MACHO_SLICE_INVALID_MAGIC"
            )
        }

        let headerSize = is64Bit ? 32 : 28
        guard length >= headerSize,
              let cpuType = readUInt32(reader, at: base + 4, bigEndian: isBigEndian),
              let cpuSubtype = readUInt32(reader, at: base + 8, bigEndian: isBigEndian),
              let ncmds = readUInt32(reader, at: base + 16, bigEndian: isBigEndian),
              let sizeofcmds = readUInt32(reader, at: base + 20, bigEndian: isBigEndian) else {
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "Mach-O header is truncated.",
                code: "MACHO_HEADER_TRUNCATED"
            )
        }

        guard ncmds <= maxLoadCommands else {
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "Mach-O contains an excessive number of load commands.",
                code: "MACHO_EXCESSIVE_LOAD_COMMANDS"
            )
        }

        let (commandsEnd, cmdOverflow) = (base + headerSize).addingReportingOverflow(Int(sizeofcmds))
        guard !cmdOverflow, commandsEnd <= sliceEnd else {
            throw VelaError.archiveUnsafe(
                stage: "macho_inspection",
                summary: "Mach-O load commands extend beyond slice bounds.",
                code: "MACHO_LOAD_COMMANDS_OUT_OF_BOUNDS"
            )
        }

        var cursor = base + headerSize
        var isEncrypted = false
        var codeSigOffset: UInt32?
        var codeSigSize: UInt32?
        var minOSVersion: String?

        for _ in 0..<ncmds {
            guard cursor + 8 <= commandsEnd,
                  let cmd = readUInt32(reader, at: cursor, bigEndian: isBigEndian),
                  let cmdsize = readUInt32(reader, at: cursor + 4, bigEndian: isBigEndian),
                  cmdsize >= 8 else {
                throw VelaError.archiveUnsafe(
                    stage: "macho_inspection",
                    summary: "Mach-O load command is malformed.",
                    code: "MACHO_MALFORMED_LOAD_COMMAND"
                )
            }
            let (nextCursor, nextOverflow) = cursor.addingReportingOverflow(Int(cmdsize))
            guard !nextOverflow, nextCursor <= commandsEnd else {
                throw VelaError.archiveUnsafe(
                    stage: "macho_inspection",
                    summary: "Mach-O load command size exceeds header boundary.",
                    code: "MACHO_LOAD_COMMAND_OVERFLOW"
                )
            }

            if cmd == lcEncryptionInfo || cmd == lcEncryptionInfo64 {
                if cmdsize >= 20, let cryptID = readUInt32(reader, at: cursor + 16, bigEndian: isBigEndian) {
                    if cryptID != 0 {
                        isEncrypted = true
                    }
                }
            } else if cmd == lcCodeSignature {
                if cmdsize >= 16,
                   let dataOff = readUInt32(reader, at: cursor + 8, bigEndian: isBigEndian),
                   let dataSize = readUInt32(reader, at: cursor + 12, bigEndian: isBigEndian) {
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
            cpuType: cpuType,
            cpuSubtype: cpuSubtype,
            architectureName: architectureName(cpuType: cpuType, cpuSubtype: cpuSubtype),
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            is64Bit: is64Bit,
            isLittleEndian: !isBigEndian,
            isFairPlayEncrypted: isEncrypted,
            codeSignatureOffset: codeSigOffset,
            codeSignatureSize: codeSigSize,
            minimumOSVersion: minOSVersion
        )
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
        case 0x0100_000C: // CPU_TYPE_ARM64
            return maskedSubtype == 2 ? "arm64e" : "arm64"
        case 0x0200_000C: // CPU_TYPE_ARM64_32
            return "arm64_32"
        case 0x0000_000C: // CPU_TYPE_ARM
            return "armv7"
        case 0x0100_0007: // CPU_TYPE_X86_64
            return "x86_64"
        case 0x0000_0007: // CPU_TYPE_I386
            return "i386"
        default:
            return String(format: "cpu_0x%x", cpuType)
        }
    }
}
