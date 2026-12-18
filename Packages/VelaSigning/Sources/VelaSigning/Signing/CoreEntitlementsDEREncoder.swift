import Foundation
import VelaCore

/// Encodes Apple entitlement property-list dictionaries into CoreEntitlements v1 DER format
/// (`CSMAGIC_EMBEDDED_DER_ENTITLEMENTS = 0xFADE7172`).
public enum CoreEntitlementsDEREncoder: Sendable {
    public static let magicDEREntitlements: UInt32 = 0xFADE7172
    private static let application16ConstructedTag: UInt8 = 0x70
    private static let context16ConstructedTag: UInt8 = 0xB0
    private static let maxNestingDepth = 32

    public static func encode(_ dictionary: [String: Any]) throws -> Data {
        let entries = try encodeSortedEntries(dictionary, depth: 0)
        var dictContent = Data()
        dictContent.reserveCapacity(entries.reduce(0) { $0 + $1.count })
        for entry in entries {
            dictContent.append(entry)
        }
        let version = ASN1DERWriter.integer(1)
        let dictNode = ASN1DERWriter.tagged(context16ConstructedTag, content: dictContent)
        return ASN1DERWriter.tagged(application16ConstructedTag, content: version + dictNode)
    }

    public static func encode(xmlPlistData: Data) throws -> Data {
        guard let plist = try? PropertyListSerialization.propertyList(from: xmlPlistData, options: [], format: nil),
              let dict = plist as? [String: Any] else {
            throw VelaError.archiveUnsafe(
                stage: "entitlements_der",
                summary: "Entitlements XML property list could not be decoded for DER encoding.",
                code: "ENTITLEMENTS_DER_INVALID_PLIST"
            )
        }
        return try encode(dict)
    }

    public static func encodeBlob(_ dictionary: [String: Any]) throws -> Data {
        let derPayload = try encode(dictionary)
        return wrapBlob(derPayload: derPayload)
    }

    public static func wrapBlob(derPayload: Data) -> Data {
        var out = Data()
        out.reserveCapacity(8 + derPayload.count)
        var magicBE = magicDEREntitlements.bigEndian
        var lengthBE = UInt32(8 + derPayload.count).bigEndian
        withUnsafeBytes(of: &magicBE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &lengthBE) { out.append(contentsOf: $0) }
        out.append(derPayload)
        return out
    }

    private static func encodeSortedEntries(_ dictionary: [String: Any], depth: Int) throws -> [Data] {
        guard depth <= maxNestingDepth else {
            throw VelaError.archiveUnsafe(
                stage: "entitlements_der",
                summary: "Entitlements dictionary exceeds maximum supported nesting depth.",
                code: "ENTITLEMENTS_DER_DEPTH_EXCEEDED"
            )
        }
        let sortedKeys = dictionary.keys.sorted { lhs, rhs in
            Data(lhs.utf8).lexicographicallyPrecedes(Data(rhs.utf8))
        }
        var pairs: [Data] = []
        pairs.reserveCapacity(sortedKeys.count)
        for key in sortedKeys {
            guard let rawValue = dictionary[key] else { continue }
            let keyDER = ASN1DERWriter.utf8String(key)
            let valueDER = try encodeValue(rawValue, keyPath: key, depth: depth + 1)
            pairs.append(ASN1DERWriter.sequence([keyDER, valueDER]))
        }
        return pairs
    }

    private static func encodeValue(_ value: Any, keyPath: String, depth: Int) throws -> Data {
        guard depth <= maxNestingDepth else {
            throw VelaError.archiveUnsafe(
                stage: "entitlements_der",
                summary: "Entitlement value for '\(keyPath)' exceeds maximum nesting depth.",
                code: "ENTITLEMENTS_DER_DEPTH_EXCEEDED"
            )
        }

        if let boolVal = value as? Bool, type(of: value) == Bool.self {
            return ASN1DERWriter.boolean(boolVal)
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return ASN1DERWriter.boolean(number.boolValue)
            }
            return ASN1DERWriter.integer(number.int64Value)
        }
        if let str = value as? String {
            return ASN1DERWriter.utf8String(str)
        }
        if let data = value as? Data {
            return ASN1DERWriter.octetString(data)
        }
        if let dict = value as? [String: Any] {
            let entries = try encodeSortedEntries(dict, depth: depth)
            return ASN1DERWriter.sequence(entries)
        }
        if let array = value as? [Any] {
            let encoded = try array.map { try encodeValue($0, keyPath: keyPath, depth: depth + 1) }
            return ASN1DERWriter.sequence(encoded)
        }

        throw VelaError.archiveUnsafe(
            stage: "entitlements_der",
            summary: "Entitlement '\(keyPath)' uses an unsupported value type for CoreEntitlements DER encoding.",
            code: "ENTITLEMENTS_DER_UNSUPPORTED_TYPE"
        )
    }
}
