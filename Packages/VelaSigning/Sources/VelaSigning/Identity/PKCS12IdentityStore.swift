import Foundation
import VelaCore

private struct StoredPKCS12Blob: Sendable, Codable {
    let p12Data: Data
    let passphrase: String
    let leafCertificateDER: Data
    let certificateChainDER: [Data]
}

/// Manages signing identities stored exclusively in `KeychainVault` under `.hostOnly` scope.
/// Never falls back to UserDefaults and fails closed on Keychain errors.
public actor PKCS12IdentityStore {
    public static let keychainService = "app.vela.signing.identities"
    private static let indexAccount = "identity-index-v1"

    private let vault: KeychainVault
    private let accessGroup: String?
    private let importer: any PKCS12ImporterProtocol
    private let trustEvaluator: any IdentityTrustEvaluatorProtocol
    private var recordsByFingerprint: [String: SigningIdentityRecord] = [:]

    public init(
        vault: KeychainVault,
        accessGroup: String? = nil,
        importer: any PKCS12ImporterProtocol = SystemPKCS12Importer(),
        trustEvaluator: any IdentityTrustEvaluatorProtocol = SystemIdentityTrustEvaluator()
    ) {
        self.vault = vault
        self.accessGroup = accessGroup
        self.importer = importer
        self.trustEvaluator = trustEvaluator
    }

    public func loadPersistedIndex() async throws {
        let key = makeHostOnlyKey(account: Self.indexAccount)
        if let saved: [SigningIdentityRecord] = try await vault.loadCodable([SigningIdentityRecord].self, for: key) {
            recordsByFingerprint = Dictionary(
                saved.map { ($0.fingerprintSHA256, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
        }
    }

    /// Imports a PKCS#12 identity, checks private key possession, validates optional expected team,
    /// evaluates non-blocking trust, and persists exclusively in `KeychainVault` (`.hostOnly`).
    public func importIdentity(
        p12Data: Data,
        passphrase: String,
        expectedHostTeamID: String? = nil,
        now: Date = Date()
    ) async throws -> SigningIdentityRecord {
        let material = try importer.extract(p12Data: p12Data, passphrase: passphrase)
        guard material.hasPrivateKey else {
            throw VelaError.credentialMissing(
                stage: "p12_import",
                summary: "Vela recognizes this certificate, but the matching private signing key is missing.",
                action: "Import a PKCS#12 file that includes its private key.",
                code: "P12_MISSING_PRIVATE_KEY"
            )
        }

        if let expectedTeam = expectedHostTeamID,
           let actualTeam = material.certificateInfo.organizationalUnit,
           expectedTeam != actualTeam {
            throw VelaError.credentialInvalid(
                stage: "p12_import",
                summary: "This certificate belongs to a different signing team than the installed Vela app.",
                action: "Choose an identity from the same signing team or review a team change explicitly.",
                code: "P12_TEAM_MISMATCH"
            )
        }

        let trustStatus: CertificateTrustStatus
        if material.certificateInfo.isExpired(at: now) {
            trustStatus = .expired
        } else {
            trustStatus = await trustEvaluator.evaluate(
                certificateDER: material.leafCertificateDER,
                chainDER: material.certificateChainDER,
                referenceDate: now
            )
        }

        let fingerprint = material.certificateInfo.sha256Fingerprint
        let accountName = "p12-\(fingerprint)"
        let blob = StoredPKCS12Blob(
            p12Data: p12Data,
            passphrase: passphrase,
            leafCertificateDER: material.leafCertificateDER,
            certificateChainDER: material.certificateChainDER
        )
        // Fail closed: if Keychain write fails, nothing is committed to memory or insecure defaults.
        try await vault.storeCodable(blob, for: makeHostOnlyKey(account: accountName))

        let record = SigningIdentityRecord(
            fingerprintSHA256: fingerprint,
            commonName: material.certificateInfo.commonName ?? "Signing Certificate",
            teamID: material.certificateInfo.organizationalUnit,
            organization: material.certificateInfo.organization,
            notBefore: material.certificateInfo.notBefore,
            notAfter: material.certificateInfo.notAfter,
            hasPrivateKey: true,
            trustStatus: trustStatus,
            lastTrustCheckedAt: now,
            keychainAccount: accountName
        )

        var indexToPersist = recordsByFingerprint
        indexToPersist[fingerprint] = record
        try await vault.storeCodable(Array(indexToPersist.values), for: makeHostOnlyKey(account: Self.indexAccount))

        // Re-merge into live actor state after suspension so concurrent imports/removals are never overwritten.
        recordsByFingerprint[fingerprint] = record
        if Set(recordsByFingerprint.keys) != Set(indexToPersist.keys) {
            try await vault.storeCodable(Array(recordsByFingerprint.values), for: makeHostOnlyKey(account: Self.indexAccount))
        }
        return record
    }

    public func recheckTrust(
        for fingerprintSHA256: String,
        now: Date = Date()
    ) async throws -> SigningIdentityRecord {
        guard let existing = recordsByFingerprint[fingerprintSHA256] else {
            throw VelaError.credentialMissing(
                stage: "trust_recheck",
                summary: "Saved signing identity was not found.",
                code: "IDENTITY_NOT_FOUND"
            )
        }
        guard let blob = try await vault.loadCodable(
            StoredPKCS12Blob.self,
            for: makeHostOnlyKey(account: existing.keychainAccount)
        ) else {
            throw VelaError.credentialMissing(
                stage: "trust_recheck",
                summary: "The signing key material is no longer accessible in Keychain.",
                code: "IDENTITY_MATERIAL_MISSING"
            )
        }

        let newStatus: CertificateTrustStatus
        if existing.isExpired(at: now) {
            newStatus = .expired
        } else {
            newStatus = await trustEvaluator.evaluate(
                certificateDER: blob.leafCertificateDER,
                chainDER: blob.certificateChainDER,
                referenceDate: now
            )
        }

        guard var current = recordsByFingerprint[fingerprintSHA256] else {
            throw VelaError.credentialMissing(
                stage: "trust_recheck",
                summary: "Saved signing identity was removed while trust evaluation was running.",
                code: "IDENTITY_REMOVED_DURING_RECHECK"
            )
        }
        current.trustStatus = newStatus
        current.lastTrustCheckedAt = now

        var indexToPersist = recordsByFingerprint
        indexToPersist[fingerprintSHA256] = current
        try await vault.storeCodable(Array(indexToPersist.values), for: makeHostOnlyKey(account: Self.indexAccount))

        guard recordsByFingerprint[fingerprintSHA256] != nil else {
            throw VelaError.credentialMissing(
                stage: "trust_recheck",
                summary: "Saved signing identity was removed before trust update completed.",
                code: "IDENTITY_REMOVED_DURING_RECHECK"
            )
        }
        recordsByFingerprint[fingerprintSHA256] = current
        if Set(recordsByFingerprint.keys) != Set(indexToPersist.keys) {
            try await vault.storeCodable(Array(recordsByFingerprint.values), for: makeHostOnlyKey(account: Self.indexAccount))
        }
        return current
    }

    public func listIdentities() -> [SigningIdentityRecord] {
        recordsByFingerprint.values.sorted { $0.fingerprintSHA256 < $1.fingerprintSHA256 }
    }

    public func identity(for fingerprintSHA256: String) -> SigningIdentityRecord? {
        recordsByFingerprint[fingerprintSHA256]
    }

    /// Loads the stored PKCS#12 payload and passphrase from `.hostOnly` KeychainVault,
    /// imports it strictly in memory (`kSecImportToMemoryOnly`), and returns a ready-to-sign credential.
    public func loadSigningCredential(for fingerprintSHA256: String) async throws -> LoadedSigningCredential {
        guard let existing = recordsByFingerprint[fingerprintSHA256] else {
            throw VelaError.credentialMissing(
                stage: "credential_load",
                summary: "Saved signing identity was not found.",
                code: "IDENTITY_NOT_FOUND"
            )
        }
        guard let blob = try await vault.loadCodable(
            StoredPKCS12Blob.self,
            for: makeHostOnlyKey(account: existing.keychainAccount)
        ) else {
            throw VelaError.credentialMissing(
                stage: "credential_load",
                summary: "The signing key material is no longer accessible in Keychain.",
                code: "IDENTITY_MATERIAL_MISSING"
            )
        }

        let systemImporter = (importer as? SystemPKCS12Importer) ?? SystemPKCS12Importer()
        let loaded = try systemImporter.loadCredential(p12Data: blob.p12Data, passphrase: blob.passphrase)

        var mergedChain: [Data] = [loaded.leafCertificateDER]
        var seen: Set<Data> = [loaded.leafCertificateDER]
        for certDER in loaded.certificateChainDER + blob.certificateChainDER {
            if seen.insert(certDER).inserted {
                mergedChain.append(certDER)
            }
        }

        return LoadedSigningCredential(
            privateKey: loaded.privateKey,
            leafCertificateDER: loaded.leafCertificateDER,
            certificateChainDER: mergedChain,
            certificateInfo: loaded.certificateInfo,
            teamIdentifier: existing.teamID ?? loaded.teamIdentifier
        )
    }

    public func removeIdentity(fingerprintSHA256: String) async throws {
        guard let existing = recordsByFingerprint[fingerprintSHA256] else { return }
        try await vault.deleteSecret(for: makeHostOnlyKey(account: existing.keychainAccount))
        recordsByFingerprint.removeValue(forKey: fingerprintSHA256)
        try await vault.storeCodable(Array(recordsByFingerprint.values), for: makeHostOnlyKey(account: Self.indexAccount))
    }

    /// Evaluates every app affected (including Vela itself) before replacing a signing credential.
    public func credentialReplacementImpact(
        replacing outgoing: SigningIdentityRecord,
        with incoming: SigningIdentityRecord,
        installedApps: [AppRecord]
    ) -> CredentialReplacementImpact {
        let teamChanged = outgoing.teamID != incoming.teamID
        let affected = installedApps.filter { app in
            app.signingCertificateFingerprint == outgoing.fingerprintSHA256
                || (outgoing.teamID != nil && app.signingTeamID == outgoing.teamID)
        }
        let includesHost = affected.contains(where: \.isHostApp)
        let warning: String
        if teamChanged {
            warning = "Replacing this credential changes the signing team for \(affected.count) app(s). Existing app data may become inaccessible unless backed up first."
        } else {
            warning = "Replacing this credential affects \(affected.count) app(s) on the same team. Back up important data before re-signing."
        }
        return CredentialReplacementImpact(
            outgoingFingerprint: outgoing.fingerprintSHA256,
            incomingFingerprint: incoming.fingerprintSHA256,
            teamChanged: teamChanged,
            affectedApps: affected,
            includesVelaHost: includesHost,
            warningSummary: warning
        )
    }

    private func makeHostOnlyKey(account: String) -> KeychainItemKey {
        KeychainItemKey(
            service: Self.keychainService,
            account: account,
            accessGroup: accessGroup,
            scope: .hostOnly
        )
    }
}
