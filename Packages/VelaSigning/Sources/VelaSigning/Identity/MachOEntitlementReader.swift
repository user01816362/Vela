import CryptoKit
import Foundation
import VelaCore

public struct SignedExecutableEvidence: Sendable, Codable, Hashable {
    public let codeDirectoryIdentifier: String?
    public let codeDirectoryTeamID: String?
    public let codeDirectorySHA256: String?
    public let entitlements: EntitlementSet
    public let leafCertificateFingerprint: String?
    public let leafCertificateTeamOU: String?
    public let leafCertificateExpiry: Date?
    public let hasEmbeddedSignature: Bool
    public let isFairPlayEncrypted: Bool
    public let architecture: String

    public init(
        codeDirectoryIdentifier: String?,
        codeDirectoryTeamID: String?,
        codeDirectorySHA256: String?,
        entitlements: EntitlementSet,
        leafCertificateFingerprint: String?,
        leafCertificateTeamOU: String?,
        leafCertificateExpiry: Date?,
        hasEmbeddedSignature: Bool,
        isFairPlayEncrypted: Bool,
        architecture: String
    ) {
        self.codeDirectoryIdentifier = codeDirectoryIdentifier
        self.codeDirectoryTeamID = codeDirectoryTeamID
        self.codeDirectorySHA256 = codeDirectorySHA256
        self.entitlements = entitlements
        self.leafCertificateFingerprint = leafCertificateFingerprint
        self.leafCertificateTeamOU = leafCertificateTeamOU
        self.leafCertificateExpiry = leafCertificateExpiry
        self.hasEmbeddedSignature = hasEmbeddedSignature
        self.isFairPlayEncrypted = isFairPlayEncrypted
        self.architecture = architecture
    }
}

/// Bounds-checked pure-Swift parser for Mach-O `LC_CODE_SIGNATURE` SuperBlob structures:
/// `CSSLOT_CODEDIRECTORY`, `CSSLOT_ENTITLEMENTS`, and `CSSLOT_SIGNATURESLOT`.
public enum MachOEntitlementReader: Sendable {
    private static let magicSuperBlob: UInt32 = 0xFADE0CC0
    private static let magicCodeDirectory: UInt32 = 0xFADE0C02
    private static let magicEntitlements: UInt32 = 0xFADE7171
    private static let magicBlobWrapper: UInt32 = 0xFADE0B01

    private static let slotCodeDirectory: UInt32 = 0x0
    private static let slotEntitlements: UInt32 = 0x5
    private static let slotSignature: UInt32 = 0x10000
    private static let maxSuperBlobEntries: UInt32 = 64

    public static func read(from machOData: Data) throws -> SignedExecutableEvidence {
        let inspection = try MachOHeaderInspector.inspect(machOData)
        guard let preferredSlice = selectPreferredSlice(from: inspection.slices) else {
            throw VelaError.archiveUnsafe(
                stage: "code_signature_read",
                summary: "Executable contains no readable Mach-O slices.",
                code: "CODESIG_NO_SLICE"
            )
        }

        guard let sigOffset = preferredSlice.codeSignatureOffset,
              let sigSize = preferredSlice.codeSignatureSize,
              sigSize >= 12 else {
            return SignedExecutableEvidence(
                codeDirectoryIdentifier: nil,
                codeDirectoryTeamID: nil,
                codeDirectorySHA256: nil,
                entitlements: EntitlementSet(),
                leafCertificateFingerprint: nil,
                leafCertificateTeamOU: nil,
                leafCertificateExpiry: nil,
                hasEmbeddedSignature: false,
                isFairPlayEncrypted: preferredSlice.isFairPlayEncrypted,
                architecture: preferredSlice.architectureName
            )
        }

        let reader = SafeDataReader(data: machOData)
        guard preferredSlice.sliceOffset <= UInt64(Int.max) else {
            throw VelaError.archiveUnsafe(
                stage: "code_signature_read",
                summary: "Mach-O slice offset overflows.",
                code: "CODESIG_SLICE_OVERFLOW"
            )
        }
        let (superBlobStart, startOverflow) = Int(preferredSlice.sliceOffset).addingReportingOverflow(Int(sigOffset))
        guard !startOverflow,
              let superBlobData = reader.slice(at: superBlobStart, length: Int(sigSize)) else {
            throw VelaError.archiveUnsafe(
                stage: "code_signature_read",
                summary: "LC_CODE_SIGNATURE bounds exceed executable file size.",
                code: "CODESIG_OUT_OF_BOUNDS"
            )
        }

        return try parseSuperBlob(
            superBlobData,
            isFairPlayEncrypted: preferredSlice.isFairPlayEncrypted,
            architecture: preferredSlice.architectureName
        )
    }

    public static func parseSuperBlob(
        _ superBlobData: Data,
        isFairPlayEncrypted: Bool = false,
        architecture: String = "arm64"
    ) throws -> SignedExecutableEvidence {
        let reader = SafeDataReader(data: superBlobData)
        guard let magic = reader.readUInt32BE(at: 0),
              magic == magicSuperBlob,
              let totalLength = reader.readUInt32BE(at: 4),
              let blobCount = reader.readUInt32BE(at: 8),
              totalLength >= 12,
              Int(totalLength) <= reader.count,
              blobCount <= maxSuperBlobEntries else {
            throw VelaError.archiveUnsafe(
                stage: "code_signature_read",
                summary: "Embedded code signature SuperBlob header is invalid.",
                code: "CODESIG_INVALID_SUPERBLOB"
            )
        }

        var codeDirIdentifier: String?
        var codeDirTeamID: String?
        var codeDirHash: String?
        var entitlements = EntitlementSet()
        var leafFingerprint: String?
        var leafTeamOU: String?
        var leafExpiry: Date?

        for idx in 0..<Int(blobCount) {
            let indexOffset = 12 + idx * 8
            guard let slotType = reader.readUInt32BE(at: indexOffset),
                  let blobOffset = reader.readUInt32BE(at: indexOffset + 4),
                  Int(blobOffset) + 8 <= Int(totalLength),
                  let blobMagic = reader.readUInt32BE(at: Int(blobOffset)),
                  let blobLength = reader.readUInt32BE(at: Int(blobOffset) + 4),
                  blobLength >= 8 else {
                throw VelaError.archiveUnsafe(
                    stage: "code_signature_read",
                    summary: "Code signature blob index is malformed or out of bounds.",
                    code: "CODESIG_MALFORMED_BLOB_INDEX"
                )
            }

            let blobStart = Int(blobOffset)
            let (blobEnd, endOverflow) = blobStart.addingReportingOverflow(Int(blobLength))
            guard !endOverflow, blobEnd <= Int(totalLength) else {
                throw VelaError.archiveUnsafe(
                    stage: "code_signature_read",
                    summary: "Code signature blob extends past SuperBlob boundary.",
                    code: "CODESIG_BLOB_OUT_OF_BOUNDS"
                )
            }

            if slotType == slotCodeDirectory && blobMagic == magicCodeDirectory {
                if let blobBytes = reader.slice(at: blobStart, length: Int(blobLength)) {
                    let parsedCD = parseCodeDirectory(blobBytes)
                    codeDirIdentifier = parsedCD.identifier
                    codeDirTeamID = parsedCD.teamID
                    codeDirHash = parsedCD.sha256
                }
            } else if slotType == slotEntitlements && blobMagic == magicEntitlements {
                let payloadLen = Int(blobLength) - 8
                if payloadLen > 0, let plistData = reader.slice(at: blobStart + 8, length: payloadLen) {
                    entitlements = try parseEntitlementsPlist(plistData)
                }
            } else if slotType == slotSignature && blobMagic == magicBlobWrapper {
                let payloadLen = Int(blobLength) - 8
                if payloadLen > 0, let cmsData = reader.slice(at: blobStart + 8, length: payloadLen) {
                    if let cert = X509CertificateParser.extractFirstCertificate(fromCMSOrDER: cmsData) {
                        leafFingerprint = cert.sha256Fingerprint
                        leafTeamOU = cert.organizationalUnit
                        leafExpiry = cert.notAfter
                    }
                }
            }
        }

        return SignedExecutableEvidence(
            codeDirectoryIdentifier: codeDirIdentifier,
            codeDirectoryTeamID: codeDirTeamID,
            codeDirectorySHA256: codeDirHash,
            entitlements: entitlements,
            leafCertificateFingerprint: leafFingerprint,
            leafCertificateTeamOU: leafTeamOU,
            leafCertificateExpiry: leafExpiry,
            hasEmbeddedSignature: true,
            isFairPlayEncrypted: isFairPlayEncrypted,
            architecture: architecture
        )
    }

    private struct ParsedCodeDirectory {
        let identifier: String?
        let teamID: String?
        let sha256: String
    }

    private static func parseCodeDirectory(_ blobData: Data) -> ParsedCodeDirectory {
        let reader = SafeDataReader(data: blobData)
        let digest = SHA256.hash(data: blobData).map { String(format: "%02x", $0) }.joined()
        let version = reader.readUInt32BE(at: 8) ?? 0
        let identOffset = reader.readUInt32BE(at: 20) ?? 0

        let identifier: String? = (identOffset > 0 && Int(identOffset) < reader.count)
            ? reader.readCString(at: Int(identOffset), maxLength: 512)
            : nil

        let teamID: String?
        if version >= 0x20200,
           let teamOffset = reader.readUInt32BE(at: 48),
           teamOffset > 0,
           Int(teamOffset) < reader.count {
            teamID = reader.readCString(at: Int(teamOffset), maxLength: 128)
        } else {
            teamID = nil
        }

        return ParsedCodeDirectory(identifier: identifier, teamID: teamID, sha256: digest)
    }

    private static func parseEntitlementsPlist(_ data: Data) throws -> EntitlementSet {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            throw VelaError.archiveUnsafe(
                stage: "code_signature_read",
                summary: "Embedded entitlements XML property list is malformed.",
                code: "CODESIG_MALFORMED_ENTITLEMENTS"
            )
        }
        return EntitlementSet(propertyListDictionary: dict)
    }

    private static func selectPreferredSlice(from slices: [MachOSliceDescriptor]) -> MachOSliceDescriptor? {
        slices.first(where: { $0.architectureName == "arm64e" })
            ?? slices.first(where: { $0.architectureName == "arm64" })
            ?? slices.first
    }
}
