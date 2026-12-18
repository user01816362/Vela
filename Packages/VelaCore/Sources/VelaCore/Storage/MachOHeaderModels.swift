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
        minimumOSVersion: String?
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
