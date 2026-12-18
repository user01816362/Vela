import CryptoKit
import Foundation
import VelaCore

public struct CodeDirectoryInput: Sendable {
    public let identifier: String
    public let teamID: String?
    public let isAdHoc: Bool
    public let codeLimit: UInt64
    public let execSegBase: UInt64
    public let execSegLimit: UInt64
    public let fileType: UInt32
    public let infoPlistSHA256: Data?
    public let requirementsBlobSHA256: Data?
    public let codeResourcesSHA256: Data?
    public let xmlEntitlementsBlobSHA256: Data?
    public let derEntitlementsBlobSHA256: Data?

    public init(
        identifier: String,
        teamID: String? = nil,
        isAdHoc: Bool,
        codeLimit: UInt64,
        execSegBase: UInt64,
        execSegLimit: UInt64,
        fileType: UInt32,
        infoPlistSHA256: Data? = nil,
        requirementsBlobSHA256: Data? = nil,
        codeResourcesSHA256: Data? = nil,
        xmlEntitlementsBlobSHA256: Data? = nil,
        derEntitlementsBlobSHA256: Data? = nil
    ) {
        self.identifier = identifier
        self.teamID = teamID
        self.isAdHoc = isAdHoc
        self.codeLimit = codeLimit
        self.execSegBase = execSegBase
        self.execSegLimit = execSegLimit
        self.fileType = fileType
        self.infoPlistSHA256 = infoPlistSHA256
        self.requirementsBlobSHA256 = requirementsBlobSHA256
        self.codeResourcesSHA256 = codeResourcesSHA256
        self.xmlEntitlementsBlobSHA256 = xmlEntitlementsBlobSHA256
        self.derEntitlementsBlobSHA256 = derEntitlementsBlobSHA256
    }
}

public struct BuiltCodeDirectory: Sendable, Equatable {
    public let blobData: Data
    public let sha256Digest: Data
    public let cdHash20: Data

    public init(blobData: Data) {
        self.blobData = blobData
        let full = Data(SHA256.hash(data: blobData))
        self.sha256Digest = full
        self.cdHash20 = Data(full.prefix(20))
    }
}

/// Builds Apple `CS_CodeDirectory` v0x20400 blobs, empty Requirements blobs,
/// typed member blobs, and `CSMAGIC_EMBEDDED_SIGNATURE` SuperBlobs.
public enum CodeDirectoryBuilder: Sendable {
    public static let magicSuperBlob: UInt32 = 0xFADE0CC0
    public static let magicCodeDirectory: UInt32 = 0xFADE0C02
    public static let magicRequirements: UInt32 = 0xFADE0C01
    public static let magicEntitlementsXML: UInt32 = 0xFADE7171
    public static let magicEntitlementsDER: UInt32 = 0xFADE7172
    public static let magicBlobWrapper: UInt32 = 0xFADE0B01

    public static let slotCodeDirectory: UInt32 = 0x00000000
    public static let slotRequirements: UInt32 = 0x00000002
    public static let slotEntitlementsXML: UInt32 = 0x00000005
    public static let slotEntitlementsDER: UInt32 = 0x00000007
    public static let slotSignature: UInt32 = 0x00010000

    public static let version20400: UInt32 = 0x00020400
    public static let flagAdHoc: UInt32 = 0x00000002
    public static let execSegFlagMainBinary: UInt64 = 0x00000001
    public static let pageSizeBytes = 4096
    private static let pageSizeShift: UInt8 = 12
    private static let hashSizeSHA256: UInt8 = 32
    private static let hashTypeSHA256: UInt8 = 2
    private static let headerLengthV20400: UInt32 = 88

    public static func buildCodeDirectory(
        input: CodeDirectoryInput,
        sliceData: Data
    ) throws -> BuiltCodeDirectory {
        guard input.codeLimit <= UInt64(sliceData.count) else {
            throw VelaError.archiveUnsafe(
                stage: "code_directory",
                summary: "Mach-O codeLimit exceeds slice byte length.",
                code: "CD_CODE_LIMIT_EXCEEDS_SLICE"
            )
        }
        let codeLimitInt = Int(input.codeLimit)
        let nCodeSlots = (codeLimitInt + pageSizeBytes - 1) / pageSizeBytes
        var codeHashes = Data()
        codeHashes.reserveCapacity(nCodeSlots * Int(hashSizeSHA256))

        let base = sliceData.startIndex
        var offset = 0
        while offset < codeLimitInt {
            let end = min(offset + pageSizeBytes, codeLimitInt)
            let page = sliceData[(base + offset)..<(base + end)]
            codeHashes.append(contentsOf: SHA256.hash(data: page))
            offset = end
        }
        return try assembleCodeDirectory(input: input, nCodeSlots: UInt32(nCodeSlots), codeHashes: codeHashes)
    }

    public static func buildCodeDirectory(
        input: CodeDirectoryInput,
        fileHandle: FileHandle,
        sliceFileOffset: UInt64
    ) throws -> BuiltCodeDirectory {
        try fileHandle.seek(toOffset: sliceFileOffset)
        let nCodeSlots = Int((input.codeLimit + UInt64(pageSizeBytes) - 1) / UInt64(pageSizeBytes))
        var codeHashes = Data()
        codeHashes.reserveCapacity(nCodeSlots * Int(hashSizeSHA256))

        var remaining = input.codeLimit
        while remaining > 0 {
            let toRead = Int(min(UInt64(pageSizeBytes), remaining))
            guard let page = try fileHandle.read(upToCount: toRead), page.count == toRead else {
                throw VelaError.archiveUnsafe(
                    stage: "code_directory",
                    summary: "Unexpected end of file while hashing Mach-O code pages.",
                    code: "CD_TRUNCATED_SLICE"
                )
            }
            codeHashes.append(contentsOf: SHA256.hash(data: page))
            remaining -= UInt64(toRead)
        }
        return try assembleCodeDirectory(input: input, nCodeSlots: UInt32(nCodeSlots), codeHashes: codeHashes)
    }

    public static func emptyRequirementsBlob() -> Data {
        var out = Data()
        out.reserveCapacity(12)
        appendUInt32BE(magicRequirements, to: &out)
        appendUInt32BE(12, to: &out)
        appendUInt32BE(0, to: &out)
        return out
    }

    public static func wrapBlob(magic: UInt32, payload: Data) -> Data {
        var out = Data()
        out.reserveCapacity(8 + payload.count)
        appendUInt32BE(magic, to: &out)
        appendUInt32BE(UInt32(8 + payload.count), to: &out)
        out.append(payload)
        return out
    }

    public static func buildSuperBlob(blobs: [(slot: UInt32, data: Data)]) -> Data {
        let sorted = blobs.sorted { $0.slot < $1.slot }
        let indexSize = 12 + sorted.count * 8
        let totalLength = indexSize + sorted.reduce(0) { $0 + $1.data.count }

        var superBlob = Data()
        superBlob.reserveCapacity(totalLength)
        appendUInt32BE(magicSuperBlob, to: &superBlob)
        appendUInt32BE(UInt32(totalLength), to: &superBlob)
        appendUInt32BE(UInt32(sorted.count), to: &superBlob)

        var runningOffset = indexSize
        for entry in sorted {
            appendUInt32BE(entry.slot, to: &superBlob)
            appendUInt32BE(UInt32(runningOffset), to: &superBlob)
            runningOffset += entry.data.count
        }
        for entry in sorted {
            superBlob.append(entry.data)
        }
        return superBlob
    }

    private static func assembleCodeDirectory(
        input: CodeDirectoryInput,
        nCodeSlots: UInt32,
        codeHashes: Data
    ) throws -> BuiltCodeDirectory {
        guard !input.identifier.isEmpty else {
            throw VelaError.credentialInvalid(
                stage: "code_directory",
                summary: "CodeDirectory identifier cannot be empty.",
                code: "CD_EMPTY_IDENTIFIER"
            )
        }

        let identBytes = Data(input.identifier.utf8) + Data([0])
        let effectiveTeamID: String? = (!input.isAdHoc && !(input.teamID ?? "").isEmpty) ? input.teamID : nil
        let teamBytes = effectiveTeamID.map { Data($0.utf8) + Data([0]) } ?? Data()

        var specialMap: [Int: Data] = [:]
        if let h1 = input.infoPlistSHA256 { specialMap[1] = h1 }
        if let h2 = input.requirementsBlobSHA256 { specialMap[2] = h2 }
        if let h3 = input.codeResourcesSHA256 { specialMap[3] = h3 }
        if let h5 = input.xmlEntitlementsBlobSHA256 { specialMap[5] = h5 }
        if let h7 = input.derEntitlementsBlobSHA256 { specialMap[7] = h7 }

        let nSpecialSlots = UInt32(specialMap.keys.max() ?? 0)
        let identOffset = headerLengthV20400
        let teamOffset: UInt32 = teamBytes.isEmpty ? 0 : (identOffset + UInt32(identBytes.count))
        let specialStart = identOffset + UInt32(identBytes.count + teamBytes.count)
        let hashOffset = specialStart + nSpecialSlots * UInt32(hashSizeSHA256)
        let totalLength = hashOffset + UInt32(codeHashes.count)

        let flags: UInt32 = input.isAdHoc ? flagAdHoc : 0
        let codeLimit32: UInt32 = input.codeLimit <= UInt64(UInt32.max) ? UInt32(input.codeLimit) : 0
        let codeLimit64: UInt64 = input.codeLimit <= UInt64(UInt32.max) ? 0 : input.codeLimit
        let execSegFlags: UInt64 = input.fileType == 2 ? execSegFlagMainBinary : 0

        var blob = Data()
        blob.reserveCapacity(Int(totalLength))
        appendUInt32BE(magicCodeDirectory, to: &blob)    // 0..3
        appendUInt32BE(totalLength, to: &blob)           // 4..7
        appendUInt32BE(version20400, to: &blob)          // 8..11
        appendUInt32BE(flags, to: &blob)                 // 12..15
        appendUInt32BE(hashOffset, to: &blob)            // 16..19
        appendUInt32BE(identOffset, to: &blob)           // 20..23
        appendUInt32BE(nSpecialSlots, to: &blob)         // 24..27
        appendUInt32BE(nCodeSlots, to: &blob)            // 28..31
        appendUInt32BE(codeLimit32, to: &blob)           // 32..35
        blob.append(contentsOf: [hashSizeSHA256, hashTypeSHA256, 0, pageSizeShift]) // 36..39
        appendUInt32BE(0, to: &blob)                     // 40..43 spare2
        appendUInt32BE(0, to: &blob)                     // 44..47 scatterOffset
        appendUInt32BE(teamOffset, to: &blob)            // 48..51 teamOffset
        appendUInt32BE(0, to: &blob)                     // 52..55 spare3
        appendUInt64BE(codeLimit64, to: &blob)           // 56..63 codeLimit64
        appendUInt64BE(input.execSegBase, to: &blob)     // 64..71 execSegBase
        appendUInt64BE(input.execSegLimit, to: &blob)    // 72..79 execSegLimit
        appendUInt64BE(execSegFlags, to: &blob)          // 80..87 execSegFlags

        blob.append(identBytes)
        blob.append(teamBytes)

        let zeroSlot = Data(repeating: 0, count: Int(hashSizeSHA256))
        if nSpecialSlots > 0 {
            for slot in stride(from: Int(nSpecialSlots), through: 1, by: -1) {
                let digest = specialMap[slot]
                if let digest, digest.count == Int(hashSizeSHA256) {
                    blob.append(digest)
                } else {
                    blob.append(zeroSlot)
                }
            }
        }
        blob.append(codeHashes)
        return BuiltCodeDirectory(blobData: blob)
    }

    private static func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendUInt64BE(_ value: UInt64, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }
}
