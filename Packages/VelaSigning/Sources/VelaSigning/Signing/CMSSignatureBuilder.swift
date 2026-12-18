import CryptoKit
import Foundation
import Security
import VelaCore

/// Builds RFC 5652 PKCS#7 detached CMS `SignedData` structures for Apple Code Signing,
/// including Apple `CDHashes` (`1.2.840.113635.100.9.1`) and `CDHashes2` (`1.2.840.113635.100.9.2`)
/// signed attributes, signed via `SecKeyCreateSignature` (RSA PKCS#1 v1.5 SHA-256 / ECDSA X9.62 SHA-256).
public enum CMSSignatureBuilder: Sendable {
    private static let oidData: [UInt64] = [1, 2, 840, 113549, 1, 7, 1]
    private static let oidSignedData: [UInt64] = [1, 2, 840, 113549, 1, 7, 2]
    private static let oidSHA256: [UInt64] = [2, 16, 840, 1, 101, 3, 4, 2, 1]
    private static let oidContentType: [UInt64] = [1, 2, 840, 113549, 1, 9, 3]
    private static let oidMessageDigest: [UInt64] = [1, 2, 840, 113549, 1, 9, 4]
    private static let oidSigningTime: [UInt64] = [1, 2, 840, 113549, 1, 9, 5]
    private static let oidAppleCDHashes: [UInt64] = [1, 2, 840, 113635, 100, 9, 1]
    private static let oidAppleCDHashes2: [UInt64] = [1, 2, 840, 113635, 100, 9, 2]
    private static let oidRSAEncryption: [UInt64] = [1, 2, 840, 113549, 1, 1, 1]
    private static let oidECDSAWithSHA256: [UInt64] = [1, 2, 840, 10045, 4, 3, 2]

    public static func buildSignatureBlob(
        codeDirectoryData: Data,
        credential: LoadedSigningCredential,
        signingDate: Date = Date()
    ) throws -> Data {
        let cmsDER = try buildCMS(
            codeDirectoryData: codeDirectoryData,
            credential: credential,
            signingDate: signingDate
        )
        return CodeDirectoryBuilder.wrapBlob(
            magic: CodeDirectoryBuilder.magicBlobWrapper,
            payload: cmsDER
        )
    }

    public static func buildCMS(
        codeDirectoryData: Data,
        credential: LoadedSigningCredential,
        signingDate: Date = Date()
    ) throws -> Data {
        let cdHash32 = Data(SHA256.hash(data: codeDirectoryData))
        let cdHash20 = Data(cdHash32.prefix(20))

        let issuerAndSerial = try ASN1DERWriter.extractIssuerAndSerial(
            fromCertificateDER: credential.leafCertificateDER
        )
        let sidDER = ASN1DERWriter.sequence([
            issuerAndSerial.issuerTLV,
            issuerAndSerial.serialNumberTLV,
        ])

        let sha256AlgWithNull = ASN1DERWriter.sequence([
            ASN1DERWriter.oid(oidSHA256),
            ASN1DERWriter.null(),
        ])
        let sha256AlgNoParams = ASN1DERWriter.sequence([
            ASN1DERWriter.oid(oidSHA256),
        ])

        let cdHashesPlist = try PropertyListSerialization.data(
            fromPropertyList: ["cdhashes": [cdHash20]],
            format: .xml,
            options: 0
        )
        let cdHashes2Entry = ASN1DERWriter.sequence([
            sha256AlgNoParams,
            ASN1DERWriter.octetString(cdHash32),
        ])

        let signedAttributes: [Data] = [
            makeAttribute(oid: oidContentType, values: [ASN1DERWriter.oid(oidData)]),
            makeAttribute(oid: oidSigningTime, values: [encodeSigningTime(signingDate)]),
            makeAttribute(oid: oidMessageDigest, values: [ASN1DERWriter.octetString(cdHash32)]),
            makeAttribute(oid: oidAppleCDHashes, values: [ASN1DERWriter.octetString(cdHashesPlist)]),
            makeAttribute(oid: oidAppleCDHashes2, values: [cdHashes2Entry]),
        ]

        // RFC 5652 §5.4: Signed attributes are hashed/signed as universal SET OF (0x31),
        // then embedded into SignerInfo with [0] IMPLICIT (0xA0) preserving exact DER sort order.
        let sortedAttrsContent = ASN1DERWriter.setContent(signedAttributes)
        let toBeSignedDER = ASN1DERWriter.tlv(tag: 0x31, content: sortedAttrsContent)
        let implicitSignedAttrsDER = ASN1DERWriter.tagged(0xA0, content: sortedAttrsContent)

        let (secAlgorithm, sigAlgIdentifierDER) = resolveSignatureAlgorithm(for: credential.privateKey)
        let rawSignature = try sign(message: toBeSignedDER, privateKey: credential.privateKey, algorithm: secAlgorithm)

        let signerInfo = ASN1DERWriter.sequence([
            ASN1DERWriter.integer(1),
            sidDER,
            sha256AlgWithNull,
            implicitSignedAttrsDER,
            sigAlgIdentifierDER,
            ASN1DERWriter.octetString(rawSignature),
        ])

        let certsDER = encodeCertificateSet(
            leafDER: credential.leafCertificateDER,
            chainDER: credential.certificateChainDER
        )
        let encapContentInfo = ASN1DERWriter.sequence([
            ASN1DERWriter.oid(oidData),
        ])
        let signedData = ASN1DERWriter.sequence([
            ASN1DERWriter.integer(1),
            ASN1DERWriter.set([sha256AlgWithNull]),
            encapContentInfo,
            ASN1DERWriter.tagged(0xA0, content: certsDER),
            ASN1DERWriter.set([signerInfo]),
        ])

        return ASN1DERWriter.sequence([
            ASN1DERWriter.oid(oidSignedData),
            ASN1DERWriter.tagged(0xA0, content: signedData),
        ])
    }

    private static func makeAttribute(oid: [UInt64], values: [Data]) -> Data {
        ASN1DERWriter.sequence([
            ASN1DERWriter.oid(oid),
            ASN1DERWriter.set(values),
        ])
    }

    private static func encodeSigningTime(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let year = calendar.component(.year, from: date)
        if year >= 1950 && year <= 2049 {
            return ASN1DERWriter.utcTime(date)
        }
        return ASN1DERWriter.generalizedTime(date)
    }

    private static func encodeCertificateSet(leafDER: Data, chainDER: [Data]) -> Data {
        var ordered: [Data] = [leafDER]
        var seen: Set<Data> = [leafDER]
        for cert in chainDER where seen.insert(cert).inserted {
            ordered.append(cert)
        }
        var out = Data()
        out.reserveCapacity(ordered.reduce(0) { $0 + $1.count })
        for cert in ordered {
            out.append(cert)
        }
        return out
    }

    private static func resolveSignatureAlgorithm(for privateKey: SecKey) -> (SecKeyAlgorithm, Data) {
        let attrs = (SecKeyCopyAttributes(privateKey) as? [String: Any]) ?? [:]
        let rawKeyType = attrs[kSecAttrKeyType as String]
        let keyType = (rawKeyType as? String) ?? (rawKeyType as? NSNumber)?.stringValue
        if keyType == (kSecAttrKeyTypeECSECPrimeRandom as String) {
            return (
                .ecdsaSignatureMessageX962SHA256,
                ASN1DERWriter.sequence([ASN1DERWriter.oid(oidECDSAWithSHA256)])
            )
        }
        return (
            .rsaSignatureMessagePKCS1v15SHA256,
            ASN1DERWriter.sequence([ASN1DERWriter.oid(oidRSAEncryption), ASN1DERWriter.null()])
        )
    }

    private static func sign(
        message: Data,
        privateKey: SecKey,
        algorithm: SecKeyAlgorithm
    ) throws -> Data {
        guard SecKeyIsAlgorithmSupported(privateKey, .sign, algorithm) else {
            throw VelaError.credentialInvalid(
                stage: "cms_sign",
                summary: "Signing private key does not support SHA-256 CMS signature generation.",
                code: "CMS_UNSUPPORTED_KEY_ALGORITHM"
            )
        }
        var cfError: Unmanaged<CFError>?
        guard let signatureCF = SecKeyCreateSignature(privateKey, algorithm, message as CFData, &cfError) else {
            let reason = cfError.map { ($0.takeRetainedValue() as Error).localizedDescription }
                ?? "Unknown Security signing error."
            throw VelaError.credentialInvalid(
                stage: "cms_sign",
                summary: "Failed to generate CMS code signature: \(reason)",
                code: "CMS_SIGN_FAILED"
            )
        }
        return signatureCF as Data
    }
}
