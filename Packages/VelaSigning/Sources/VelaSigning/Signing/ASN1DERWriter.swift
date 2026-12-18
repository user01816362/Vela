import Foundation
import VelaCore

public struct X509IssuerAndSerial: Sendable, Equatable {
    public let issuerTLV: Data
    public let serialNumberTLV: Data

    public init(issuerTLV: Data, serialNumberTLV: Data) {
        self.issuerTLV = issuerTLV
        self.serialNumberTLV = serialNumberTLV
    }
}

/// Minimal canonical X.690 ASN.1 DER serializer and X.509 IssuerAndSerialNumber TLV extractor.
public enum ASN1DERWriter: Sendable {
    public static func encodeLength(_ length: Int) -> Data {
        precondition(length >= 0, "DER length must be non-negative")
        if length < 0x80 {
            return Data([UInt8(length)])
        } else if length <= 0xFF {
            return Data([0x81, UInt8(length)])
        } else if length <= 0xFFFF {
            return Data([0x82, UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
        } else if length <= 0xFF_FFFF {
            return Data([
                0x83,
                UInt8((length >> 16) & 0xFF),
                UInt8((length >> 8) & 0xFF),
                UInt8(length & 0xFF),
            ])
        } else {
            let value = UInt32(length)
            return Data([
                0x84,
                UInt8((value >> 24) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8(value & 0xFF),
            ])
        }
    }

    public static func tlv(tag: UInt8, content: Data) -> Data {
        let lenBytes = encodeLength(content.count)
        var out = Data()
        out.reserveCapacity(1 + lenBytes.count + content.count)
        out.append(tag)
        out.append(lenBytes)
        out.append(content)
        return out
    }

    public static func tagged(_ tag: UInt8, content: Data) -> Data {
        tlv(tag: tag, content: content)
    }

    public static func boolean(_ value: Bool) -> Data {
        Data([0x01, 0x01, value ? 0xFF : 0x00])
    }

    public static func null() -> Data {
        Data([0x05, 0x00])
    }

    public static func integer(_ value: Int) -> Data {
        integer(Int64(value))
    }

    public static func integer(_ value: Int64) -> Data {
        var bytes: [UInt8] = withUnsafeBytes(of: value.bigEndian) { Array($0) }
        while bytes.count > 1 {
            if bytes[0] == 0x00 && (bytes[1] & 0x80) == 0 {
                bytes.removeFirst()
            } else if bytes[0] == 0xFF && (bytes[1] & 0x80) != 0 {
                bytes.removeFirst()
            } else {
                break
            }
        }
        return tlv(tag: 0x02, content: Data(bytes))
    }

    public static func integer(bigEndianUnsigned bytes: Data) -> Data {
        var trimmed = Array(bytes)
        while trimmed.count > 1 && trimmed[0] == 0x00 {
            trimmed.removeFirst()
        }
        if trimmed.isEmpty {
            trimmed = [0x00]
        } else if (trimmed[0] & 0x80) != 0 {
            trimmed.insert(0x00, at: 0)
        }
        return tlv(tag: 0x02, content: Data(trimmed))
    }

    public static func utf8String(_ string: String) -> Data {
        tlv(tag: 0x0C, content: Data(string.utf8))
    }

    public static func octetString(_ data: Data) -> Data {
        tlv(tag: 0x04, content: data)
    }

    public static func bitString(_ data: Data, unusedBits: UInt8 = 0) -> Data {
        var content = Data()
        content.reserveCapacity(1 + data.count)
        content.append(unusedBits)
        content.append(data)
        return tlv(tag: 0x03, content: content)
    }

    public static func oid(_ arcs: [UInt64]) -> Data {
        guard arcs.count >= 2 else {
            return tlv(tag: 0x06, content: Data())
        }
        var content = Data()
        content.append(UInt8(truncatingIfNeeded: arcs[0] * 40 + arcs[1]))
        for arc in arcs.dropFirst(2) {
            if arc == 0 {
                content.append(0x00)
                continue
            }
            var encoded: [UInt8] = []
            var value = arc
            while value > 0 {
                encoded.append(UInt8(value & 0x7F))
                value >>= 7
            }
            for idx in stride(from: encoded.count - 1, through: 0, by: -1) {
                let byte = idx == 0 ? encoded[idx] : (encoded[idx] | 0x80)
                content.append(byte)
            }
        }
        return tlv(tag: 0x06, content: content)
    }

    public static func utcTime(_ date: Date) -> Data {
        let comps = utcDateComponents(from: date)
        let yy = (((comps.year ?? 2000) % 100) + 100) % 100
        let formatted = String(
            format: "%02d%02d%02d%02d%02d%02dZ",
            yy,
            comps.month ?? 1,
            comps.day ?? 1,
            comps.hour ?? 0,
            comps.minute ?? 0,
            comps.second ?? 0
        )
        return tlv(tag: 0x17, content: Data(formatted.utf8))
    }

    public static func generalizedTime(_ date: Date) -> Data {
        let comps = utcDateComponents(from: date)
        let formatted = String(
            format: "%04d%02d%02d%02d%02d%02dZ",
            comps.year ?? 2000,
            comps.month ?? 1,
            comps.day ?? 1,
            comps.hour ?? 0,
            comps.minute ?? 0,
            comps.second ?? 0
        )
        return tlv(tag: 0x18, content: Data(formatted.utf8))
    }

    public static func sequence(_ elements: [Data]) -> Data {
        var content = Data()
        content.reserveCapacity(elements.reduce(0) { $0 + $1.count })
        for element in elements {
            content.append(element)
        }
        return tlv(tag: 0x30, content: content)
    }

    /// Returns the concatenated elements canonically sorted by raw DER byte order (X.690 §11.6).
    public static func setContent(_ elements: [Data]) -> Data {
        let sorted = elements.sorted { lhs, rhs in
            lhs.lexicographicallyPrecedes(rhs)
        }
        var content = Data()
        content.reserveCapacity(sorted.reduce(0) { $0 + $1.count })
        for element in sorted {
            content.append(element)
        }
        return content
    }

    public static func set(_ elements: [Data]) -> Data {
        tlv(tag: 0x31, content: setContent(elements))
    }

    /// Extracts the verbatim DER TLV bytes for `issuer` and `serialNumber` from an X.509 leaf certificate.
    public static func extractIssuerAndSerial(fromCertificateDER derData: Data) throws -> X509IssuerAndSerial {
        let normalized = Data(derData)
        let reader = SafeDataReader(data: normalized)

        guard let certNode = X509CertificateParser.readNode(in: reader, at: 0), certNode.tag == 0x30,
              let tbsNode = X509CertificateParser.readNode(in: reader, at: certNode.contentOffset), tbsNode.tag == 0x30 else {
            throw VelaError.credentialInvalid(
                stage: "asn1_extract",
                summary: "Certificate DER is missing a valid outer Certificate or TBSCertificate sequence.",
                code: "X509_DER_MALFORMED"
            )
        }

        let tbsChildren = X509CertificateParser.readChildren(in: reader, container: tbsNode)
        var index = 0
        if index < tbsChildren.count, tbsChildren[index].tag == 0xA0 {
            index += 1
        }
        guard index + 2 < tbsChildren.count else {
            throw VelaError.credentialInvalid(
                stage: "asn1_extract",
                summary: "Certificate TBSCertificate does not contain serialNumber and issuer fields.",
                code: "X509_DER_INCOMPLETE"
            )
        }

        let serialNode = tbsChildren[index]
        let issuerNode = tbsChildren[index + 2]
        guard serialNode.tag == 0x02, issuerNode.tag == 0x30 else {
            throw VelaError.credentialInvalid(
                stage: "asn1_extract",
                summary: "Certificate serialNumber or issuer ASN.1 tag is invalid.",
                code: "X509_DER_INVALID_FIELDS"
            )
        }

        let serialStart = serialNode.contentOffset - (serialNode.totalLength - serialNode.contentLength)
        let issuerStart = issuerNode.contentOffset - (issuerNode.totalLength - issuerNode.contentLength)
        guard let serialTLV = reader.slice(at: serialStart, length: serialNode.totalLength),
              let issuerTLV = reader.slice(at: issuerStart, length: issuerNode.totalLength) else {
            throw VelaError.credentialInvalid(
                stage: "asn1_extract",
                summary: "Could not slice issuer or serialNumber TLV from certificate DER.",
                code: "X509_DER_SLICE_FAILED"
            )
        }
        return X509IssuerAndSerial(issuerTLV: issuerTLV, serialNumberTLV: serialTLV)
    }

    private static func utcDateComponents(from date: Date) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }
}
