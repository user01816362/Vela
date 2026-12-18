import CryptoKit
import Foundation
import VelaCore

public struct MachOSigningOptions: Sendable {
    public let identifier: String
    public let teamID: String?
    public let infoPlistSHA256: Data?
    public let codeResourcesSHA256: Data?
    public let entitlementsXMLData: Data?
    public let entitlementsDERData: Data?
    public let credential: LoadedSigningCredential?
    public let signingDate: Date

    public init(
        identifier: String,
        teamID: String? = nil,
        infoPlistSHA256: Data? = nil,
        codeResourcesSHA256: Data? = nil,
        entitlementsXMLData: Data? = nil,
        entitlementsDERData: Data? = nil,
        credential: LoadedSigningCredential? = nil,
        signingDate: Date = Date()
    ) {
        self.identifier = identifier
        self.teamID = teamID ?? credential?.teamIdentifier
        self.infoPlistSHA256 = infoPlistSHA256
        self.codeResourcesSHA256 = codeResourcesSHA256
        self.entitlementsXMLData = entitlementsXMLData
        self.entitlementsDERData = entitlementsDERData
        self.credential = credential
        self.signingDate = signingDate
    }
}

public struct SignedMachOResult: Sendable, Equatable {
    public let cdHash20: Data
    public let cdHash32: Data
    public let architectures: [String]
    public let evidence: SignedExecutableEvidence

    public init(cdHash20: Data, cdHash32: Data, architectures: [String], evidence: SignedExecutableEvidence) {
        self.cdHash20 = cdHash20
        self.cdHash32 = cdHash32
        self.architectures = architectures
        self.evidence = evidence
    }
}

/// Re-signs thin 32/64-bit and FAT32/FAT64 universal Mach-O binaries atomically in pure Swift 6,
/// updating `__LINKEDIT` and `LC_CODE_SIGNATURE` before hashing and self-verifying with `MachOEntitlementReader`.
public enum MachOCodeSignatureWriter: Sendable {
    private static let magicFat32BE: UInt32 = 0xCAFEBABE
    private static let magicFat64BE: UInt32 = 0xCAFEBABF
    private static let magicFat64LE: UInt32 = 0xBFBAFECA
    private static let lcCodeSignature: UInt32 = 0x1D
    private static let cpuTypeARM64: UInt32 = 0x0100_000C
    private static let cpuTypeARM64_32: UInt32 = 0x0200_000C

    public static func signExecutable(at executableURL: URL, options: MachOSigningOptions) throws -> SignedMachOResult {
        let fm = FileManager.default
        let originalPerms = ((try? fm.attributesOfItem(atPath: executableURL.path))?[.posixPermissions] as? NSNumber)?.intValue
        let (signedData, result) = try signData(try Data(contentsOf: executableURL), options: options)

        let parentDir = executableURL.deletingLastPathComponent()
        let tempURL = parentDir.appendingPathComponent(".\(executableURL.lastPathComponent).sign-\(UUID().uuidString).tmp")
        var committed = false
        defer { if !committed { try? fm.removeItem(at: tempURL) } }

        try signedData.write(to: tempURL, options: [.atomic])
        if let perms = originalPerms {
            try? fm.setAttributes([.posixPermissions: NSNumber(value: perms)], ofItemAtPath: tempURL.path)
        }
        _ = try fm.replaceItemAt(executableURL, withItemAt: tempURL, backupItemName: nil, options: .usingNewMetadataOnly)
        committed = true
        return result
    }

    public static func signData(_ originalData: Data, options: MachOSigningOptions) throws -> (Data, SignedMachOResult) {
        let normalized = Data(originalData)
        let inspection = try MachOHeaderInspector.inspect(normalized)
        guard !inspection.isFairPlayEncrypted else {
            throw VelaError.fairPlayEncrypted(stage: "macho_signing")
        }
        guard !inspection.slices.isEmpty else {
            throw fail("Mach-O binary contains no signable architecture slices.", "MACHO_NO_SLICES")
        }

        let finalData: Data
        let preferredCD: BuiltCodeDirectory

        if inspection.isUniversalFat {
            let origMagicBE = SafeDataReader(data: normalized).readUInt32BE(at: 0) ?? magicFat32BE
            let wasFat64 = (origMagicBE == magicFat64BE || origMagicBE == magicFat64LE)
            var signedSlices: [(descriptor: MachOSliceDescriptor, data: Data, cd: BuiltCodeDirectory)] = []
            signedSlices.reserveCapacity(inspection.slices.count)
            for slice in inspection.slices {
                let start = Int(slice.sliceOffset)
                let sliceBytes = Data(normalized[start..<(start + Int(slice.sliceSize))])
                let signed = try signThinSlice(sliceBytes, descriptor: slice, options: options)
                signedSlices.append((slice, signed.data, signed.cd))
            }
            finalData = rebuildFatBinary(slices: signedSlices, originallyFat64: wasFat64)
            preferredCD = selectPreferredCD(from: signedSlices)
        } else {
            let signed = try signThinSlice(normalized, descriptor: inspection.slices[0], options: options)
            finalData = signed.data
            preferredCD = signed.cd
        }

        let evidence = try MachOEntitlementReader.read(from: finalData)
        guard evidence.hasEmbeddedSignature, evidence.codeDirectoryIdentifier == options.identifier else {
            throw fail("Self-verification of newly written Mach-O code signature failed.", "MACHO_SELF_VERIFY_FAILED")
        }

        let result = SignedMachOResult(
            cdHash20: preferredCD.cdHash20,
            cdHash32: preferredCD.sha256Digest,
            architectures: inspection.architectures,
            evidence: evidence
        )
        return (finalData, result)
    }

    private static func signThinSlice(
        _ sliceData: Data,
        descriptor slice: MachOSliceDescriptor,
        options: MachOSigningOptions
    ) throws -> (data: Data, cd: BuiltCodeDirectory) {
        let requirementsBlob = CodeDirectoryBuilder.emptyRequirementsBlob()
        let requirementsHash = Data(SHA256.hash(data: requirementsBlob))
        let xmlBlob = options.entitlementsXMLData.map {
            CodeDirectoryBuilder.wrapBlob(magic: CodeDirectoryBuilder.magicEntitlementsXML, payload: $0)
        }
        let xmlBlobHash = xmlBlob.map { Data(SHA256.hash(data: $0)) }
        let derBlob = options.entitlementsDERData.map { CoreEntitlementsDEREncoder.wrapBlob(derPayload: $0) }
        let derBlobHash = derBlob.map { Data(SHA256.hash(data: $0)) }

        let minValidCodeSigOffset = UInt64(slice.headerSize) + UInt64(slice.sizeOfLoadCommands)
        let lcCodeSigOffset: UInt64
        let rawCodeLimit: UInt64
        let insertingNewCommand: Bool

        if let existingCmdOff = slice.codeSignatureCommandOffset {
            lcCodeSigOffset = existingCmdOff
            insertingNewCommand = false
            if let sigOff = slice.codeSignatureOffset,
               UInt64(sigOff) >= minValidCodeSigOffset,
               UInt64(sigOff) <= UInt64(sliceData.count) {
                rawCodeLimit = UInt64(sigOff)
            } else {
                rawCodeLimit = UInt64(sliceData.count)
            }
        } else {
            if let firstSection = slice.firstSectionFileOffset, minValidCodeSigOffset + 16 > firstSection {
                throw fail("Mach-O header lacks padding space to insert LC_CODE_SIGNATURE.", "MACHO_NO_HEADER_PADDING")
            }
            lcCodeSigOffset = minValidCodeSigOffset
            rawCodeLimit = UInt64(sliceData.count)
            insertingNewCommand = true
        }

        let codeLimit = alignUp(rawCodeLimit, to: 16)
        guard codeLimit <= UInt64(UInt32.max) else {
            throw fail("Mach-O slice exceeds 32-bit LC_CODE_SIGNATURE dataoff limit.", "MACHO_CODE_LIMIT_OVERFLOW")
        }

        var working = Data(sliceData.prefix(Int(rawCodeLimit)))
        if codeLimit > rawCodeLimit {
            working.append(Data(repeating: 0, count: Int(codeLimit - rawCodeLimit)))
        }
        if insertingNewCommand {
            writeUInt32(slice.loadCommandCount + 1, to: &working, at: 16, littleEndian: slice.isLittleEndian)
            writeUInt32(slice.sizeOfLoadCommands + 16, to: &working, at: 20, littleEndian: slice.isLittleEndian)
            writeUInt32(lcCodeSignature, to: &working, at: Int(lcCodeSigOffset), littleEndian: slice.isLittleEndian)
            writeUInt32(16, to: &working, at: Int(lcCodeSigOffset + 4), littleEndian: slice.isLittleEndian)
        }

        func buildSuperBlob(for buffer: Data) throws -> (superBlob: Data, cd: BuiltCodeDirectory) {
            let cdInput = CodeDirectoryInput(
                identifier: options.identifier, teamID: options.teamID, isAdHoc: options.credential == nil,
                codeLimit: codeLimit, execSegBase: slice.textSegmentFileOffset, execSegLimit: slice.textSegmentFileSize,
                fileType: slice.fileType, infoPlistSHA256: options.infoPlistSHA256,
                requirementsBlobSHA256: requirementsHash, codeResourcesSHA256: options.codeResourcesSHA256,
                xmlEntitlementsBlobSHA256: xmlBlobHash, derEntitlementsBlobSHA256: derBlobHash
            )
            let cd = try CodeDirectoryBuilder.buildCodeDirectory(input: cdInput, sliceData: buffer)
            let sigBlob: Data
            if let credential = options.credential {
                sigBlob = try CMSSignatureBuilder.buildSignatureBlob(
                    codeDirectoryData: cd.blobData, credential: credential, signingDate: options.signingDate
                )
            } else {
                sigBlob = CodeDirectoryBuilder.wrapBlob(magic: CodeDirectoryBuilder.magicBlobWrapper, payload: Data())
            }
            var blobs: [(slot: UInt32, data: Data)] = [
                (CodeDirectoryBuilder.slotCodeDirectory, cd.blobData),
                (CodeDirectoryBuilder.slotRequirements, requirementsBlob),
                (CodeDirectoryBuilder.slotSignature, sigBlob),
            ]
            if let xmlBlob { blobs.append((CodeDirectoryBuilder.slotEntitlementsXML, xmlBlob)) }
            if let derBlob { blobs.append((CodeDirectoryBuilder.slotEntitlementsDER, derBlob)) }
            return (CodeDirectoryBuilder.buildSuperBlob(blobs: blobs), cd)
        }

        // Pass 1: estimate SuperBlob size (add 16 B headroom for ECDSA DER signature variance).
        patchSliceHeaders(in: &working, slice: slice, lcCodeSigOffset: lcCodeSigOffset, codeLimit: codeLimit, allocatedSigSize: 0)
        let probe = try buildSuperBlob(for: working)
        var allocatedSize = UInt32(alignUp(UInt64(probe.superBlob.count + (options.credential != nil ? 16 : 0)), to: 16))

        // Pass 2 (max 3 iterations): patch headers -> hash updated pages -> verify fit -> emit.
        for _ in 0..<3 {
            patchSliceHeaders(in: &working, slice: slice, lcCodeSigOffset: lcCodeSigOffset, codeLimit: codeLimit, allocatedSigSize: allocatedSize)
            let built = try buildSuperBlob(for: working)
            if built.superBlob.count <= Int(allocatedSize) {
                var finalSlice = working
                finalSlice.append(built.superBlob)
                let pad = Int(allocatedSize) - built.superBlob.count
                if pad > 0 { finalSlice.append(Data(repeating: 0, count: pad)) }
                return (finalSlice, built.cd)
            }
            allocatedSize = UInt32(alignUp(UInt64(built.superBlob.count + 32), to: 16))
        }
        throw fail("Code signature size failed to converge within three passes.", "MACHO_SIG_CONVERGENCE_FAILED")
    }

    private static func patchSliceHeaders(
        in buffer: inout Data,
        slice: MachOSliceDescriptor,
        lcCodeSigOffset: UInt64,
        codeLimit: UInt64,
        allocatedSigSize: UInt32
    ) {
        writeUInt32(UInt32(codeLimit), to: &buffer, at: Int(lcCodeSigOffset + 8), littleEndian: slice.isLittleEndian)
        writeUInt32(allocatedSigSize, to: &buffer, at: Int(lcCodeSigOffset + 12), littleEndian: slice.isLittleEndian)

        if let linkeditCmdOff = slice.linkeditCommandOffset {
            let newSliceSize = codeLimit + UInt64(allocatedSigSize)
            if newSliceSize >= slice.linkeditFileOffset {
                let newFileSize = newSliceSize - slice.linkeditFileOffset
                let vmPage: UInt64 = (slice.cpuType == cpuTypeARM64 || slice.cpuType == cpuTypeARM64_32) ? 0x4000 : 0x1000
                let newVMSize = max(vmPage, alignUp(newFileSize, to: vmPage))
                if slice.is64Bit {
                    writeUInt64(newVMSize, to: &buffer, at: Int(linkeditCmdOff + 32), littleEndian: slice.isLittleEndian)
                    writeUInt64(newFileSize, to: &buffer, at: Int(linkeditCmdOff + 48), littleEndian: slice.isLittleEndian)
                } else {
                    writeUInt32(UInt32(newVMSize), to: &buffer, at: Int(linkeditCmdOff + 28), littleEndian: slice.isLittleEndian)
                    writeUInt32(UInt32(newFileSize), to: &buffer, at: Int(linkeditCmdOff + 36), littleEndian: slice.isLittleEndian)
                }
            }
        }
    }

    private static func rebuildFatBinary(
        slices: [(descriptor: MachOSliceDescriptor, data: Data, cd: BuiltCodeDirectory)],
        originallyFat64: Bool
    ) -> Data {
        func computeLayout(useFat64: Bool) -> [(offset: UInt64, align: UInt32)] {
            var cursor = UInt64(8 + slices.count * (useFat64 ? 32 : 20))
            return slices.map { item in
                let defaultAlign: UInt32 = (item.descriptor.cpuType == cpuTypeARM64) ? 14 : 12
                let align = (1...16).contains(item.descriptor.fatAlign) ? item.descriptor.fatAlign : defaultAlign
                let offset = alignUp(cursor, to: UInt64(1) << align)
                cursor = offset + UInt64(item.data.count)
                return (offset, align)
            }
        }

        var useFat64 = originallyFat64
        var layout = computeLayout(useFat64: useFat64)
        if !useFat64 && zip(slices, layout).contains(where: { pair in
            pair.1.offset > UInt64(UInt32.max) || UInt64(pair.0.data.count) > UInt64(UInt32.max)
        }) {
            useFat64 = true
            layout = computeLayout(useFat64: true)
        }

        let totalSize = Int((layout.last?.offset ?? 0) + UInt64(slices.last?.data.count ?? 0))
        var out = Data()
        out.reserveCapacity(totalSize)
        appendUInt32BE(useFat64 ? magicFat64BE : magicFat32BE, to: &out)
        appendUInt32BE(UInt32(slices.count), to: &out)

        for (item, pos) in zip(slices, layout) {
            appendUInt32BE(item.descriptor.cpuType, to: &out)
            appendUInt32BE(item.descriptor.cpuSubtype, to: &out)
            if useFat64 {
                appendUInt64BE(pos.offset, to: &out); appendUInt64BE(UInt64(item.data.count), to: &out)
                appendUInt32BE(pos.align, to: &out); appendUInt32BE(0, to: &out)
            } else {
                appendUInt32BE(UInt32(pos.offset), to: &out); appendUInt32BE(UInt32(item.data.count), to: &out)
                appendUInt32BE(pos.align, to: &out)
            }
        }
        for (item, pos) in zip(slices, layout) {
            let pad = Int(pos.offset) - out.count
            if pad > 0 { out.append(Data(repeating: 0, count: pad)) }
            out.append(item.data)
        }
        return out
    }

    private static func selectPreferredCD(
        from slices: [(descriptor: MachOSliceDescriptor, data: Data, cd: BuiltCodeDirectory)]
    ) -> BuiltCodeDirectory {
        slices.first(where: { $0.descriptor.architectureName == "arm64e" })?.cd
            ?? slices.first(where: { $0.descriptor.architectureName == "arm64" })?.cd
            ?? slices[0].cd
    }

    private static func alignUp(_ value: UInt64, to alignment: UInt64) -> UInt64 {
        guard alignment > 1 else { return value }
        let remainder = value % alignment
        return remainder == 0 ? value : (value + (alignment - remainder))
    }

    private static func writeUInt32(_ value: UInt32, to data: inout Data, at offset: Int, littleEndian: Bool) {
        var encoded = littleEndian ? value.littleEndian : value.bigEndian
        withUnsafeBytes(of: &encoded) { data.replaceSubrange(offset..<(offset + 4), with: $0) }
    }

    private static func writeUInt64(_ value: UInt64, to data: inout Data, at offset: Int, littleEndian: Bool) {
        var encoded = littleEndian ? value.littleEndian : value.bigEndian
        withUnsafeBytes(of: &encoded) { data.replaceSubrange(offset..<(offset + 8), with: $0) }
    }

    private static func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendUInt64BE(_ value: UInt64, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func fail(_ summary: String, _ code: String) -> VelaError {
        VelaError.archiveUnsafe(stage: "macho_signing", summary: summary, code: code)
    }
}
