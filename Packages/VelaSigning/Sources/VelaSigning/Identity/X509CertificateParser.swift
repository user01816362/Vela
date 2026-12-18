import CryptoKit
import Foundation
import VelaCore

public struct X509CertificateInfo: Sendable, Codable, Hashable {
    public let sha256Fingerprint: String
    public let commonName: String?
    public let organizationalUnit: String?
    public let organization: String?
    public let serialNumberHex: String?
    public let notBefore: Date?
    public let notAfter: Date?

    public init(
        sha256Fingerprint: String,
        commonName: String?,
        organizationalUnit: String?,
        organization: String?,
        serialNumberHex: String?,
        notBefore: Date?,
        notAfter: Date?
    ) {
        self.sha256Fingerprint = sha256Fingerprint
        self.commonName = commonName
        self.organizationalUnit = organizationalUnit
        self.organization = organization
        self.serialNumberHex = serialNumberHex
        self.notBefore = notBefore
        self.notAfter = notAfter
    }

    public func isExpired(at date: Date = Date()) -> Bool {
        guard let notAfter else { return false }
        return date >= notAfter
    }

    public func isNotYetValid(at date: Date = Date()) -> Bool {
        guard let notBefore else { return false }
        return date < notBefore
    }
}

/// Pure-Swift bounds-checked ASN.1 DER parser for X.509 certificates.
/// Runs identically on iOS 27 and macOS 15 without macOS-only `SecCertificateCopyValues`.
public enum X509CertificateParser: Sendable {
    private static let oidCommonName: [UInt8] = [0x55, 0x04, 0x03]
    private static let oidOrganization: [UInt8] = [0x55, 0x04, 0x0A]
    private static let oidOrganizationalUnit: [UInt8] = [0x55, 0x04, 0x0B]
    private static let oidUserID: [UInt8] = [0x09, 0x92, 0x26, 0x89, 0x93, 0xF2, 0x2C, 0x64, 0x01, 0x01]

    public struct DERNode: Sendable {
        public let tag: UInt8
        public let contentOffset: Int
        public let contentLength: Int
        public let totalLength: Int
    }

    public static func parse(derData: Data) throws -> X509CertificateInfo {
        let normalized = Data(derData)
        let reader = SafeDataReader(data: normalized)
        let fingerprint = sha256Hex(normalized)

        guard let certNode = readNode(in: reader, at: 0), certNode.tag == 0x30 else {
            throw VelaError.credentialInvalid(
                stage: "certificate_parse",
                summary: "Certificate data is not a valid X.509 DER sequence.",
                code: "X509_INVALID_OUTER_SEQUENCE"
            )
        }

        guard let tbsNode = readNode(in: reader, at: certNode.contentOffset), tbsNode.tag == 0x30 else {
            throw VelaError.credentialInvalid(
                stage: "certificate_parse",
                summary: "Certificate is missing TBSCertificate sequence.",
                code: "X509_MISSING_TBS"
            )
        }

        let tbsChildren = readChildren(in: reader, container: tbsNode)
        var index = 0

        // Optional explicit [0] version tag (0xA0)
        if index < tbsChildren.count, tbsChildren[index].tag == 0xA0 {
            index += 1
        }

        guard index + 4 < tbsChildren.count else {
            throw VelaError.credentialInvalid(
                stage: "certificate_parse",
                summary: "Certificate TBSCertificate structure is incomplete.",
                code: "X509_INCOMPLETE_TBS"
            )
        }

        let serialNode = tbsChildren[index]
        let serialHex: String?
        if serialNode.tag == 0x02,
           let serialData = reader.slice(at: serialNode.contentOffset, length: serialNode.contentLength) {
            serialHex = serialData.map { String(format: "%02X", $0) }.joined()
        } else {
            serialHex = nil
        }

        // index + 1: signature algorithm, index + 2: issuer
        let validityNode = tbsChildren[index + 3]
        let subjectNode = tbsChildren[index + 4]

        let (notBefore, notAfter) = parseValidity(in: reader, validityNode: validityNode)
        let subjectAttrs = parseDistinguishedName(in: reader, nameNode: subjectNode)

        return X509CertificateInfo(
            sha256Fingerprint: fingerprint,
            commonName: subjectAttrs.commonName,
            organizationalUnit: subjectAttrs.organizationalUnit ?? subjectAttrs.userID,
            organization: subjectAttrs.organization,
            serialNumberHex: serialHex,
            notBefore: notBefore,
            notAfter: notAfter
        )
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
    }

    /// Scans an embedded CMS SignedData blob (or raw DER cert) for X.509 certificates.
    public static func extractFirstCertificate(fromCMSOrDER data: Data) -> X509CertificateInfo? {
        let normalized = Data(data)
        if let direct = try? parse(derData: normalized) {
            return direct
        }
        let reader = SafeDataReader(data: normalized)
        guard let root = readNode(in: reader, at: 0), root.tag == 0x30 else {
            return nil
        }
        return scanForEmbeddedCertificate(in: reader, container: root, depth: 0)
    }

    private static func scanForEmbeddedCertificate(
        in reader: SafeDataReader,
        container: DERNode,
        depth: Int
    ) -> X509CertificateInfo? {
        guard depth < 8 else { return nil }
        for child in readChildren(in: reader, container: container) {
            // In CMS SignedData, certificates live under context-specific [0] IMPLICIT (tag 0xA0)
            if child.tag == 0xA0 {
                for candidate in readChildren(in: reader, container: child) where candidate.tag == 0x30 {
                    let startOffset = candidate.contentOffset - (candidate.totalLength - candidate.contentLength)
                    if let certSlice = reader.slice(at: startOffset, length: candidate.totalLength),
                       let parsed = try? parse(derData: certSlice) {
                        return parsed
                    }
                }
            }
            if child.tag == 0x30 || child.tag == 0xA0 || child.tag == 0x31 {
                if let found = scanForEmbeddedCertificate(in: reader, container: child, depth: depth + 1) {
                    return found
                }
            }
        }
        return nil
    }

    public static func readNode(in reader: SafeDataReader, at offset: Int) -> DERNode? {
        guard let tag = reader.readUInt8(at: offset),
              let firstLenByte = reader.readUInt8(at: offset + 1) else {
            return nil
        }

        let contentOffset: Int
        let contentLength: Int

        if (firstLenByte & 0x80) == 0 {
            contentLength = Int(firstLenByte)
            contentOffset = offset + 2
        } else {
            let numLenBytes = Int(firstLenByte & 0x7F)
            guard numLenBytes >= 1 && numLenBytes <= 4 else { return nil }
            var lengthValue = 0
            for idx in 0..<numLenBytes {
                guard let byte = reader.readUInt8(at: offset + 2 + idx) else { return nil }
                lengthValue = (lengthValue << 8) | Int(byte)
            }
            contentLength = lengthValue
            contentOffset = offset + 2 + numLenBytes
        }

        let (endOffset, overflow) = contentOffset.addingReportingOverflow(contentLength)
        guard !overflow, endOffset <= reader.count else { return nil }
        return DERNode(
            tag: tag,
            contentOffset: contentOffset,
            contentLength: contentLength,
            totalLength: endOffset - offset
        )
    }

    public static func readChildren(in reader: SafeDataReader, container: DERNode) -> [DERNode] {
        var children: [DERNode] = []
        var cursor = container.contentOffset
        let end = container.contentOffset + container.contentLength
        while cursor < end {
            guard let node = readNode(in: reader, at: cursor), node.totalLength > 0 else {
                break
            }
            children.append(node)
            cursor += node.totalLength
        }
        return children
    }

    private struct DistinguishedNameFields {
        var commonName: String?
        var organizationalUnit: String?
        var organization: String?
        var userID: String?
    }

    private static func parseDistinguishedName(
        in reader: SafeDataReader,
        nameNode: DERNode
    ) -> DistinguishedNameFields {
        var fields = DistinguishedNameFields()
        guard nameNode.tag == 0x30 else { return fields }

        for rdnSet in readChildren(in: reader, container: nameNode) where rdnSet.tag == 0x31 {
            for attrSeq in readChildren(in: reader, container: rdnSet) where attrSeq.tag == 0x30 {
                let parts = readChildren(in: reader, container: attrSeq)
                guard parts.count >= 2,
                      parts[0].tag == 0x06,
                      let oidBytes = reader.slice(at: parts[0].contentOffset, length: parts[0].contentLength),
                      let valueString = reader.readUTF8String(at: parts[1].contentOffset, length: parts[1].contentLength) else {
                    continue
                }
                let oid = Array(oidBytes)
                if oid == oidCommonName, fields.commonName == nil {
                    fields.commonName = valueString
                } else if oid == oidOrganizationalUnit, fields.organizationalUnit == nil {
                    fields.organizationalUnit = valueString
                } else if oid == oidOrganization, fields.organization == nil {
                    fields.organization = valueString
                } else if oid == oidUserID, fields.userID == nil {
                    fields.userID = valueString
                }
            }
        }
        return fields
    }

    private static func parseValidity(
        in reader: SafeDataReader,
        validityNode: DERNode
    ) -> (Date?, Date?) {
        guard validityNode.tag == 0x30 else { return (nil, nil) }
        let items = readChildren(in: reader, container: validityNode)
        guard items.count >= 2 else { return (nil, nil) }
        return (
            parseASN1Time(in: reader, node: items[0]),
            parseASN1Time(in: reader, node: items[1])
        )
    }

    private static func parseASN1Time(in reader: SafeDataReader, node: DERNode) -> Date? {
        guard let raw = reader.readUTF8String(at: node.contentOffset, length: node.contentLength) else {
            return nil
        }
        let cleaned = raw.hasSuffix("Z") ? String(raw.dropLast()) : raw
        let chars = Array(cleaned)

        let year: Int
        let offset: Int
        if node.tag == 0x17, chars.count >= 12 {
            // UTCTime: YYMMDDHHMMSS
            guard let yy = Int(String(chars[0..<2])) else { return nil }
            year = yy >= 50 ? (1900 + yy) : (2000 + yy)
            offset = 2
        } else if node.tag == 0x18, chars.count >= 14 {
            // GeneralizedTime: YYYYMMDDHHMMSS
            guard let yyyy = Int(String(chars[0..<4])) else { return nil }
            year = yyyy
            offset = 4
        } else {
            return nil
        }

        guard let month = Int(String(chars[offset..<(offset + 2)])),
              let day = Int(String(chars[(offset + 2)..<(offset + 4)])),
              let hour = Int(String(chars[(offset + 4)..<(offset + 6)])),
              let minute = Int(String(chars[(offset + 6)..<(offset + 8)])),
              let second = Int(String(chars[(offset + 8)..<(offset + 10)])) else {
            return nil
        }

        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        components.timeZone = TimeZone(secondsFromGMT: 0)

        let calendar = Calendar(identifier: .gregorian)
        return calendar.date(from: components)
    }
}
