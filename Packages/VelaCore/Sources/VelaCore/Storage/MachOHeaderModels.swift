import Foundation

public struct MachOSliceDescriptor: Sendable, Codable, Hashable {
    public let cpuType: UInt32
    public let cpuSubtype: UInt32
    public let architectureName: String
    public let sliceOffset: UInt64
    public let sliceSize: UInt64
    public let is64Bit: Bool
    public let isLittleEndian: Bool
    public let isFairPlayEncrypted: Bool
    public let codeSignatureOffset: UInt32?
    public let codeSignatureSize: UInt32?
    public let minimumOSVersion: String?
    public let fileType: UInt32
    public let headerSize: UInt32
    public let loadCommandCount: UInt32
    public let sizeOfLoadCommands: UInt32
    public let codeSignatureCommandOffset: UInt64?
    public let textSegmentFileOffset: UInt64
    public let textSegmentFileSize: UInt64
    public let linkeditCommandOffset: UInt64?
    public let linkeditFileOffset: UInt64
    public let linkeditFileSize: UInt64
    public let linkeditVMSize: UInt64
    public let firstSectionFileOffset: UInt64?
    public let fatAlign: UInt32

    public init(
        cpuType: UInt32,
        cpuSubtype: UInt32,
        architectureName: String,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        is64Bit: Bool,
        isLittleEndian: Bool,
        isFairPlayEncrypted: Bool,
        codeSignatureOffset: UInt32?,
        codeSignatureSize: UInt32?,
        minimumOSVersion: String?,
        fileType: UInt32 = 0,
        headerSize: UInt32 = 0,
        loadCommandCount: UInt32 = 0,
        sizeOfLoadCommands: UInt32 = 0,
        codeSignatureCommandOffset: UInt64? = nil,
        textSegmentFileOffset: UInt64 = 0,
        textSegmentFileSize: UInt64 = 0,
        linkeditCommandOffset: UInt64? = nil,
        linkeditFileOffset: UInt64 = 0,
        linkeditFileSize: UInt64 = 0,
        linkeditVMSize: UInt64 = 0,
        firstSectionFileOffset: UInt64? = nil,
        fatAlign: UInt32 = 14
    ) {
        self.cpuType = cpuType
        self.cpuSubtype = cpuSubtype
        self.architectureName = architectureName
        self.sliceOffset = sliceOffset
        self.sliceSize = sliceSize
        self.is64Bit = is64Bit
        self.isLittleEndian = isLittleEndian
        self.isFairPlayEncrypted = isFairPlayEncrypted
        self.codeSignatureOffset = codeSignatureOffset
        self.codeSignatureSize = codeSignatureSize
        self.minimumOSVersion = minimumOSVersion
        self.fileType = fileType
        self.headerSize = headerSize
        self.loadCommandCount = loadCommandCount
        self.sizeOfLoadCommands = sizeOfLoadCommands
        self.codeSignatureCommandOffset = codeSignatureCommandOffset
        self.textSegmentFileOffset = textSegmentFileOffset
        self.textSegmentFileSize = textSegmentFileSize
        self.linkeditCommandOffset = linkeditCommandOffset
        self.linkeditFileOffset = linkeditFileOffset
        self.linkeditFileSize = linkeditFileSize
        self.linkeditVMSize = linkeditVMSize
        self.firstSectionFileOffset = firstSectionFileOffset
        self.fatAlign = fatAlign
    }
}

public struct MachOInspectionSummary: Sendable, Codable, Hashable {
    public let isUniversalFat: Bool
    public let slices: [MachOSliceDescriptor]
    public let architectures: [String]
    public let isFairPlayEncrypted: Bool
    public let hasCodeSignature: Bool
    public let minimumOSVersion: String?

    public init(
        isUniversalFat: Bool,
        slices: [MachOSliceDescriptor],
        architectures: [String],
        isFairPlayEncrypted: Bool,
        hasCodeSignature: Bool,
        minimumOSVersion: String?
    ) {
        self.isUniversalFat = isUniversalFat
        self.slices = slices
        self.architectures = architectures
        self.isFairPlayEncrypted = isFairPlayEncrypted
        self.hasCodeSignature = hasCodeSignature
        self.minimumOSVersion = minimumOSVersion
    }
}
