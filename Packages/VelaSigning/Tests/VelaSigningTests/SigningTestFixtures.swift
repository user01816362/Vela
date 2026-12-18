import CryptoKit
import Foundation
import VelaCore
@testable import VelaSigning

enum SigningTestFixtures {
    static func makeSyntheticX509DER(
        commonName: String = "Apple Development: Test User",
        teamOU: String = "TEAM123456",
        organization: String = "Test Org",
        notBeforeUTC: String = "260101000000Z",
        notAfterUTC: String = "280101000000Z",
        serialBytes: [UInt8] = [0x01, 0x23, 0x45, 0x67]
    ) -> Data {
        func derWrap(tag: UInt8, content: Data) -> Data {
            var out = Data([tag])
            let len = content.count
            if len < 0x80 {
                out.append(UInt8(len))
            } else if len <= 0xFF {
                out.append(0x81)
                out.append(UInt8(len))
            } else {
                out.append(0x82)
                out.append(UInt8((len >> 8) & 0xFF))
                out.append(UInt8(len & 0xFF))
            }
            out.append(content)
            return out
        }

        func makeRDN(oid: [UInt8], value: String) -> Data {
            let oidDER = derWrap(tag: 0x06, content: Data(oid))
            let strDER = derWrap(tag: 0x0C, content: Data(value.utf8))
            let seq = derWrap(tag: 0x30, content: oidDER + strDER)
            return derWrap(tag: 0x31, content: seq)
        }

        let version = derWrap(tag: 0xA0, content: derWrap(tag: 0x02, content: Data([0x02])))
        let serial = derWrap(tag: 0x02, content: Data(serialBytes))
        let sigAlg = derWrap(tag: 0x30, content: derWrap(tag: 0x06, content: Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B])))
        let issuer = derWrap(tag: 0x30, content: makeRDN(oid: [0x55, 0x04, 0x03], value: "Apple WWDR"))
        let validity = derWrap(
            tag: 0x30,
            content: derWrap(tag: 0x17, content: Data(notBeforeUTC.utf8))
                + derWrap(tag: 0x17, content: Data(notAfterUTC.utf8))
        )
        let subject = derWrap(
            tag: 0x30,
            content: makeRDN(oid: [0x55, 0x04, 0x03], value: commonName)
                + makeRDN(oid: [0x55, 0x04, 0x0B], value: teamOU)
                + makeRDN(oid: [0x55, 0x04, 0x0A], value: organization)
        )
        let spki = derWrap(tag: 0x30, content: Data([0x05, 0x00]))

        let tbs = derWrap(tag: 0x30, content: version + serial + sigAlg + issuer + validity + subject + spki)
        let sigVal = derWrap(tag: 0x03, content: Data([0x00, 0xDE, 0xAD]))
        return derWrap(tag: 0x30, content: tbs + sigAlg + sigVal)
    }

    static func makeMobileProvision(
        uuid: String = "11111111-2222-3333-4444-555555555555",
        name: String = "Vela Dev Profile",
        teamID: String = "TEAM123456",
        appIDPrefix: String? = nil,
        bundleIDPattern: String = "app.vela.reader",
        getTaskAllow: Bool = true,
        appGroups: [String] = ["group.app.vela.shared"],
        keychainGroups: [String] = ["TEAM123456.app.vela.shared"],
        provisionedDevices: [String] = ["00008130-0011223344556677"],
        provisionsAllDevices: Bool = false,
        developerCertDERs: [Data] = [],
        creationDate: Date = Date(timeIntervalSince1970: 1_750_000_000),
        expirationDate: Date = Date(timeIntervalSince1970: 1_850_000_000)
    ) throws -> Data {
        let prefix = appIDPrefix ?? teamID
        var entitlements: [String: Any] = [
            "application-identifier": "\(prefix).\(bundleIDPattern)",
            "com.apple.developer.team-identifier": teamID,
            "get-task-allow": getTaskAllow,
            "com.apple.security.application-groups": appGroups,
            "keychain-access-groups": keychainGroups,
        ]
        if !getTaskAllow {
            entitlements["get-task-allow"] = false
        }
        var dict: [String: Any] = [
            "UUID": uuid,
            "Name": name,
            "AppIDName": name,
            "TeamIdentifier": [teamID],
            "TeamName": "Vela Test Team",
            "ApplicationIdentifierPrefix": [prefix],
            "CreationDate": creationDate,
            "ExpirationDate": expirationDate,
            "Entitlements": entitlements,
            "DeveloperCertificates": developerCertDERs,
        ]
        if !provisionedDevices.isEmpty {
            dict["ProvisionedDevices"] = provisionedDevices
        }
        if provisionsAllDevices {
            dict["ProvisionsAllDevices"] = true
        }
        let xml = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        // Wrap in synthetic CMS envelope prefix/suffix bytes
        return Data([0x30, 0x82, 0x05, 0x00]) + xml + Data([0xA1, 0x04, 0x00, 0x00])
    }

    static func makeSignedMachO64(
        identifier: String = "app.vela.host",
        teamID: String = "TEAM123456",
        entitlementsDict: [String: Any],
        leafCertDER: Data? = nil
    ) throws -> Data {
        let entXML = try PropertyListSerialization.data(fromPropertyList: entitlementsDict, format: .xml, options: 0)

        // Build CodeDirectory blob (version 0x20200)
        let identBytes = Data(identifier.utf8) + Data([0])
        let teamBytes = Data(teamID.utf8) + Data([0])
        let headerLen: UInt32 = 52
        let identOffset = headerLen
        let teamOffset = identOffset + UInt32(identBytes.count)
        let cdTotalLen = teamOffset + UInt32(teamBytes.count)

        var cdBlob = Data()
        appendUInt32BE(0xFADE0C02, to: &cdBlob) // magic
        appendUInt32BE(cdTotalLen, to: &cdBlob) // length
        appendUInt32BE(0x20200, to: &cdBlob)    // version
        appendUInt32BE(0, to: &cdBlob)          // flags
        appendUInt32BE(cdTotalLen, to: &cdBlob) // hashOffset
        appendUInt32BE(identOffset, to: &cdBlob)
        appendUInt32BE(0, to: &cdBlob)          // nSpecialSlots
        appendUInt32BE(0, to: &cdBlob)          // nCodeSlots
        appendUInt32BE(0, to: &cdBlob)          // codeLimit
        cdBlob.append(contentsOf: [32, 2, 0, 12]) // sha256
        appendUInt32BE(0, to: &cdBlob)          // spare2
        appendUInt32BE(0, to: &cdBlob)          // scatterOffset
        appendUInt32BE(teamOffset, to: &cdBlob)
        cdBlob.append(identBytes)
        cdBlob.append(teamBytes)

        // Entitlements blob
        var entBlob = Data()
        appendUInt32BE(0xFADE7171, to: &entBlob)
        appendUInt32BE(UInt32(8 + entXML.count), to: &entBlob)
        entBlob.append(entXML)

        // Optional Signature blob wrapping leaf certificate DER
        var blobs: [(slot: UInt32, data: Data)] = [
            (0x0, cdBlob),
            (0x5, entBlob),
        ]
        if let leafCertDER {
            var sigBlob = Data()
            appendUInt32BE(0xFADE0B01, to: &sigBlob)
            appendUInt32BE(UInt32(8 + leafCertDER.count), to: &sigBlob)
            sigBlob.append(leafCertDER)
            blobs.append((0x10000, sigBlob))
        }

        let indexSize = 12 + blobs.count * 8
        let totalSuperSize = indexSize + blobs.reduce(0) { $0 + $1.data.count }
        var superBlob = Data()
        appendUInt32BE(0xFADE0CC0, to: &superBlob)
        appendUInt32BE(UInt32(totalSuperSize), to: &superBlob)
        appendUInt32BE(UInt32(blobs.count), to: &superBlob)

        var runningOffset = indexSize
        for item in blobs {
            appendUInt32BE(item.slot, to: &superBlob)
            appendUInt32BE(UInt32(runningOffset), to: &superBlob)
            runningOffset += item.data.count
        }
        for item in blobs {
            superBlob.append(item.data)
        }

        // Mach-O 64-bit header (32 bytes) + LC_CODE_SIGNATURE (16 bytes) = 48 bytes
        let codeSigOffset: UInt32 = 48
        var machO = Data()
        appendUInt32LE(0xFEEDFACF, to: &machO)
        appendUInt32LE(0x0100_000C, to: &machO) // arm64
        appendUInt32LE(0, to: &machO)
        appendUInt32LE(2, to: &machO) // MH_EXECUTE
        appendUInt32LE(1, to: &machO) // ncmds
        appendUInt32LE(16, to: &machO) // sizeofcmds
        appendUInt32LE(0, to: &machO)
        appendUInt32LE(0, to: &machO)

        // LC_CODE_SIGNATURE (0x1D)
        appendUInt32LE(0x1D, to: &machO)
        appendUInt32LE(16, to: &machO)
        appendUInt32LE(codeSigOffset, to: &machO)
        appendUInt32LE(UInt32(superBlob.count), to: &machO)
        machO.append(superBlob)
        return machO
    }

    static func makeAppRecord(
        id: UUID = UUID(),
        bundleID: String,
        name: String,
        copyKind: AppCopyKind = .installedOnDevice,
        isHostApp: Bool = false,
        teamID: String? = "TEAM123456",
        fingerprint: String? = "FP_ALPHA",
        expiry: Date? = nil,
        archivePath: String? = "Archives/app.ipa",
        digest: String? = nil,
        originKind: AppOriginProvenance.OriginKind = .filesImport,
        sizeBytes: Int64 = 20_000_000
    ) -> AppRecord {
        AppRecord(
            id: id,
            bundleIdentifier: bundleID,
            displayName: name,
            copyKind: copyKind,
            version: AppVersionDescriptor(
                marketingVersion: "1.0",
                buildNumber: "10",
                sizeBytes: sizeBytes,
                sha256Digest: digest
            ),
            origin: AppOriginProvenance(kind: originKind, sourceDomain: "example.com"),
            isHostApp: isHostApp,
            signingTeamID: teamID,
            signingCertificateFingerprint: fingerprint,
            effectiveExpiryDate: expiry,
            archiveRelativePath: archivePath
        )
    }

    static func makeIdentity(
        fingerprint: String = "FP_VALID_001",
        teamID: String? = "TEAM123456",
        hasPrivateKey: Bool = true,
        trustStatus: CertificateTrustStatus = .valid,
        notAfter: Date = Date(timeIntervalSince1970: 1_900_000_000)
    ) -> SigningIdentityRecord {
        SigningIdentityRecord(
            fingerprintSHA256: fingerprint,
            commonName: "Apple Development: Test",
            teamID: teamID,
            notAfter: notAfter,
            hasPrivateKey: hasPrivateKey,
            trustStatus: trustStatus,
            lastTrustCheckedAt: Date(timeIntervalSince1970: 1_800_000_000),
            keychainAccount: "p12-\(fingerprint)"
        )
    }

    static func appendUInt32LE(_ v: UInt32, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    static func appendUInt32BE(_ v: UInt32, to data: inout Data) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }
}

struct MockPKCS12Importer: PKCS12ImporterProtocol {
    let result: Result<PKCS12ExtractedMaterial, VelaError>
    let expectedPassphrase: String?

    init(
        material: PKCS12ExtractedMaterial,
        expectedPassphrase: String? = nil
    ) {
        self.result = .success(material)
        self.expectedPassphrase = expectedPassphrase
    }

    init(error: VelaError) {
        self.result = .failure(error)
        self.expectedPassphrase = nil
    }

    func extract(p12Data: Data, passphrase: String) throws -> PKCS12ExtractedMaterial {
        if let expectedPassphrase, passphrase != expectedPassphrase {
            throw VelaError.credentialInvalid(
                stage: "p12_import",
                summary: "Incorrect password for this signing identity.",
                code: "P12_WRONG_PASSPHRASE",
                isRetryable: true
            )
        }
        return try result.get()
    }
}

struct MockTrustEvaluator: IdentityTrustEvaluatorProtocol {
    let status: CertificateTrustStatus

    func evaluate(certificateDER: Data, chainDER: [Data], referenceDate: Date) async -> CertificateTrustStatus {
        status
    }
}

actor MockTargetCodeSigner: TargetCodeSignerProtocol {
    private(set) var signedTargets: [String] = []
    private(set) var invocationCount = 0

    func signTarget(
        target: SigningTargetDescriptor,
        stagedIPAURL: URL,
        profile: ProvisioningProfileInfo,
        identity: SigningIdentityRecord
    ) async throws -> String {
        invocationCount += 1
        signedTargets.append(target.mappedBundleID)
        // Simulate signing mutation on the staged copy only (original must stay untouched!)
        let marker = Data("|signed:\(target.mappedBundleID):\(identity.fingerprintSHA256)".utf8)
        let existing = try Data(contentsOf: stagedIPAURL)
        try (existing + marker).write(to: stagedIPAURL)
        return SHA256.hash(data: existing + marker).map { String(format: "%02x", $0) }.joined()
    }

    func recordedTargets() -> [String] { signedTargets }
    func count() -> Int { invocationCount }
}
