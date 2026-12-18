import Dispatch
import Foundation
import Security
import VelaCore

public enum CertificateTrustStatus: String, Sendable, Codable, Hashable, CaseIterable {
    case valid
    case revoked
    case expired
    case inconclusiveOffline
    case untrustedChain
}

public struct PKCS12ExtractedMaterial: Sendable, Codable, Hashable {
    public let leafCertificateDER: Data
    public let certificateChainDER: [Data]
    public let hasPrivateKey: Bool
    public let certificateInfo: X509CertificateInfo

    public init(
        leafCertificateDER: Data,
        certificateChainDER: [Data] = [],
        hasPrivateKey: Bool,
        certificateInfo: X509CertificateInfo
    ) {
        self.leafCertificateDER = leafCertificateDER
        self.certificateChainDER = certificateChainDER
        self.hasPrivateKey = hasPrivateKey
        self.certificateInfo = certificateInfo
    }
}

public struct SigningIdentityRecord: Identifiable, Sendable, Codable, Hashable {
    public var id: String { fingerprintSHA256 }
    public let fingerprintSHA256: String
    public let commonName: String
    public let teamID: String?
    public let organization: String?
    public let notBefore: Date?
    public let notAfter: Date?
    public let hasPrivateKey: Bool
    public var trustStatus: CertificateTrustStatus
    public var lastTrustCheckedAt: Date?
    public let keychainAccount: String

    public init(
        fingerprintSHA256: String,
        commonName: String,
        teamID: String?,
        organization: String? = nil,
        notBefore: Date? = nil,
        notAfter: Date? = nil,
        hasPrivateKey: Bool,
        trustStatus: CertificateTrustStatus,
        lastTrustCheckedAt: Date? = nil,
        keychainAccount: String
    ) {
        self.fingerprintSHA256 = fingerprintSHA256
        self.commonName = commonName
        self.teamID = teamID
        self.organization = organization
        self.notBefore = notBefore
        self.notAfter = notAfter
        self.hasPrivateKey = hasPrivateKey
        self.trustStatus = trustStatus
        self.lastTrustCheckedAt = lastTrustCheckedAt
        self.keychainAccount = keychainAccount
    }

    public func isExpired(at date: Date = Date()) -> Bool {
        guard let notAfter else { return false }
        return date >= notAfter
    }
}

public struct CredentialReplacementImpact: Sendable, Codable, Hashable {
    public let outgoingFingerprint: String
    public let incomingFingerprint: String
    public let teamChanged: Bool
    public let affectedApps: [AppRecord]
    public let includesVelaHost: Bool
    public let warningSummary: String

    public init(
        outgoingFingerprint: String,
        incomingFingerprint: String,
        teamChanged: Bool,
        affectedApps: [AppRecord],
        includesVelaHost: Bool,
        warningSummary: String
    ) {
        self.outgoingFingerprint = outgoingFingerprint
        self.incomingFingerprint = incomingFingerprint
        self.teamChanged = teamChanged
        self.affectedApps = affectedApps
        self.includesVelaHost = includesVelaHost
        self.warningSummary = warningSummary
    }
}

public struct LoadedSigningCredential: @unchecked Sendable {
    public let privateKey: SecKey
    public let leafCertificateDER: Data
    public let certificateChainDER: [Data]
    public let certificateInfo: X509CertificateInfo
    public let teamIdentifier: String?

    public init(
        privateKey: SecKey,
        leafCertificateDER: Data,
        certificateChainDER: [Data] = [],
        certificateInfo: X509CertificateInfo,
        teamIdentifier: String? = nil
    ) {
        self.privateKey = privateKey
        self.leafCertificateDER = leafCertificateDER
        self.certificateChainDER = certificateChainDER
        self.certificateInfo = certificateInfo
        self.teamIdentifier = teamIdentifier ?? certificateInfo.organizationalUnit
    }
}

public protocol PKCS12ImporterProtocol: Sendable {
    func extract(p12Data: Data, passphrase: String) throws -> PKCS12ExtractedMaterial
}

public protocol IdentityTrustEvaluatorProtocol: Sendable {
    func evaluate(certificateDER: Data, chainDER: [Data], referenceDate: Date) async -> CertificateTrustStatus
}

/// Real Apple Security PKCS#12 importer supporting empty passphrase `""` and in-memory loading.
public struct SystemPKCS12Importer: PKCS12ImporterProtocol {
    public init() {}

    public func extract(p12Data: Data, passphrase: String) throws -> PKCS12ExtractedMaterial {
        let imported = try importIdentityMaterial(p12Data: p12Data, passphrase: passphrase)
        return PKCS12ExtractedMaterial(
            leafCertificateDER: imported.leafDER,
            certificateChainDER: imported.chainDER,
            hasPrivateKey: imported.privateKey != nil,
            certificateInfo: imported.certInfo
        )
    }

    public func loadCredential(p12Data: Data, passphrase: String) throws -> LoadedSigningCredential {
        let imported = try importIdentityMaterial(p12Data: p12Data, passphrase: passphrase)
        guard let privateKey = imported.privateKey else {
            throw VelaError.credentialMissing(
                stage: "p12_load",
                summary: "This signing identity does not contain an accessible private key.",
                action: "Re-import a PKCS#12 (.p12) file that includes its private key.",
                code: "P12_MISSING_PRIVATE_KEY"
            )
        }
        let augmentedChain = Self.augmentCertificateChain(
            leafCert: imported.leafCert, leafDER: imported.leafDER, initialChainDER: imported.chainDER
        )
        return LoadedSigningCredential(
            privateKey: privateKey,
            leafCertificateDER: imported.leafDER,
            certificateChainDER: augmentedChain,
            certificateInfo: imported.certInfo,
            teamIdentifier: imported.certInfo.organizationalUnit
        )
    }

    private struct ImportedIdentityMaterial {
        let leafCert: SecCertificate
        let privateKey: SecKey?
        let leafDER: Data
        let certInfo: X509CertificateInfo
        let chainDER: [Data]
    }

    private func importIdentityMaterial(p12Data: Data, passphrase: String) throws -> ImportedIdentityMaterial {
        guard !p12Data.isEmpty else {
            throw VelaError.credentialInvalid(stage: "p12_import", summary: "The PKCS#12 file is empty.", code: "P12_EMPTY")
        }

        let options: [String: Any] = [
            kSecImportExportPassphrase as String: passphrase,
            kSecImportToMemoryOnly as String: kCFBooleanTrue as Any,
        ]
        var rawItems: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &rawItems)
        if status == errSecAuthFailed {
            throw VelaError.credentialInvalid(
                stage: "p12_import",
                summary: "Incorrect password for this signing identity.",
                action: "Re-enter the certificate password and try again.",
                code: "P12_WRONG_PASSPHRASE",
                isRetryable: true
            )
        }
        guard status == errSecSuccess else {
            throw VelaError.credentialInvalid(
                stage: "p12_import",
                summary: "The PKCS#12 identity could not be read (status \(status)).",
                action: "Export a valid .p12 file containing both certificate and private key.",
                code: "P12_DECODE_FAILED_\(status)"
            )
        }
        guard let items = rawItems as? [[String: Any]], let first = items.first else {
            throw VelaError.credentialInvalid(
                stage: "p12_import",
                summary: "No signing identities were found inside the PKCS#12 file.",
                code: "P12_NO_IDENTITIES"
            )
        }
        guard let identity: SecIdentity = Self.castCF(first[kSecImportItemIdentity as String], expectedTypeID: SecIdentityGetTypeID()) else {
            throw VelaError.credentialMissing(
                stage: "p12_import",
                summary: "This file does not contain a private signing key.",
                action: "Import a PKCS#12 (.p12) file that includes the matching private key.",
                code: "P12_MISSING_PRIVATE_KEY"
            )
        }

        var certRef: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certRef) == errSecSuccess, let leafCert = certRef else {
            throw VelaError.credentialInvalid(
                stage: "p12_import",
                summary: "Could not read the signing certificate from the imported identity.",
                code: "P12_MISSING_CERTIFICATE"
            )
        }

        var privateKeyRef: SecKey?
        let keyOK = SecIdentityCopyPrivateKey(identity, &privateKeyRef) == errSecSuccess
        let leafDER = SecCertificateCopyData(leafCert) as Data
        let certInfo = try X509CertificateParser.parse(derData: leafDER)

        var chainDER: [Data] = []
        if let rawChain = first[kSecImportItemCertChain as String] as? [Any] {
            for item in rawChain {
                if let cert: SecCertificate = Self.castCF(item, expectedTypeID: SecCertificateGetTypeID()) {
                    chainDER.append(SecCertificateCopyData(cert) as Data)
                }
            }
        }
        return ImportedIdentityMaterial(
            leafCert: leafCert, privateKey: keyOK ? privateKeyRef : nil,
            leafDER: leafDER, certInfo: certInfo, chainDER: chainDER
        )
    }

    private static func augmentCertificateChain(
        leafCert: SecCertificate,
        leafDER: Data,
        initialChainDER: [Data]
    ) -> [Data] {
        var certs: [SecCertificate] = [leafCert]
        for der in initialChainDER where der != leafDER {
            if let cert = SecCertificateCreateWithData(nil, der as CFData) { certs.append(cert) }
        }
        var ordered: [Data] = [leafDER]
        var seen: Set<Data> = [leafDER]

        var trustRef: SecTrust?
        if SecTrustCreateWithCertificates(certs as CFArray, SecPolicyCreateBasicX509(), &trustRef) == errSecSuccess,
           let trust = trustRef {
            _ = SecTrustEvaluateWithError(trust, nil)
            if let chain = SecTrustCopyCertificateChain(trust) as? [Any] {
                for item in chain {
                    if let cert: SecCertificate = castCF(item, expectedTypeID: SecCertificateGetTypeID()) {
                        let der = SecCertificateCopyData(cert) as Data
                        if seen.insert(der).inserted { ordered.append(der) }
                    }
                }
            }
        }
        for der in initialChainDER where seen.insert(der).inserted { ordered.append(der) }
        return ordered
    }

    private static func castCF<T>(_ value: Any?, expectedTypeID: CFTypeID) -> T? {
        guard let value else { return nil }
        let cfValue = value as CFTypeRef
        guard CFGetTypeID(cfValue) == expectedTypeID else { return nil }
        return cfValue as? T
    }
}

/// Non-blocking Apple Security trust evaluator distinguishing confirmed revocation
/// from offline/inconclusive checks.
public struct SystemIdentityTrustEvaluator: IdentityTrustEvaluatorProtocol {
    public init() {}

    public func evaluate(
        certificateDER: Data,
        chainDER: [Data],
        referenceDate: Date
    ) async -> CertificateTrustStatus {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "app.vela.signing.trust", qos: .userInitiated)
            queue.async {
                guard let leafCert = SecCertificateCreateWithData(nil, certificateDER as CFData) else {
                    continuation.resume(returning: .untrustedChain)
                    return
                }
                var certificates: [SecCertificate] = [leafCert]
                for der in chainDER where der != certificateDER {
                    if let cert = SecCertificateCreateWithData(nil, der as CFData) { certificates.append(cert) }
                }

                var policies: [SecPolicy] = [SecPolicyCreateBasicX509()]
                let revFlags = CFOptionFlags(kSecRevocationUseAnyAvailableMethod | kSecRevocationRequirePositiveResponse)
                if let revocationPolicy = SecPolicyCreateRevocation(revFlags) { policies.append(revocationPolicy) }

                var trustRef: SecTrust?
                guard SecTrustCreateWithCertificates(certificates as CFArray, policies as CFArray, &trustRef) == errSecSuccess,
                      let trust = trustRef else {
                    continuation.resume(returning: .inconclusiveOffline)
                    return
                }
                SecTrustSetVerifyDate(trust, referenceDate as CFDate)

                let evalStatus = SecTrustEvaluateAsyncWithError(trust, queue) { _, isTrusted, cfError in
                    continuation.resume(returning: isTrusted ? .valid : Self.classifyTrustError(cfError as Error?))
                }
                if evalStatus != errSecSuccess { continuation.resume(returning: .inconclusiveOffline) }
            }
        }
    }

    public static func classifyTrustError(_ error: Error?) -> CertificateTrustStatus {
        guard let nsError = error as NSError? else { return .inconclusiveOffline }
        switch nsError.code {
        case Int(errSecCertificateRevoked):
            return .revoked
        case Int(errSecCertificateExpired):
            return .expired
        case Int(errSecIncompleteCertRevocationCheck),
             Int(errSecNetworkFailure),
             NSURLErrorNotConnectedToInternet,
             NSURLErrorTimedOut,
             NSURLErrorCannotFindHost,
             NSURLErrorCannotConnectToHost,
             NSURLErrorNetworkConnectionLost:
            return .inconclusiveOffline
        default:
            return .untrustedChain
        }
    }
}
