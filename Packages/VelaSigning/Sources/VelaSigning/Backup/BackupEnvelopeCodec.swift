import CommonCrypto
import CryptoKit
import Foundation
import VelaCore

/// Binary envelope codec using AES-256-GCM + PBKDF2-HMAC-SHA256 (`CommonCrypto`).
/// Validates magic and format version header BEFORE key derivation or any state mutation.
public enum BackupEnvelopeCodec: Sendable {
    public static let envelopeMagic = Data("VELABKP1".utf8)
    public static let currentFormatVersion: UInt16 = 1
    public static let headerByteLength = 48
    public static let defaultPBKDF2Iterations: UInt32 = 600_000
    public static let minimumPBKDF2Iterations: UInt32 = 10_000

    public static func seal(
        plaintext: Data,
        password: String,
        flags: UInt16,
        iterations: UInt32
    ) throws -> Data {
        guard !password.isEmpty else {
            throw VelaError.credentialInvalid(
                stage: "backup_encrypt",
                summary: "A non-empty password is required to encrypt backups.",
                code: "BACKUP_EMPTY_PASSWORD"
            )
        }
        let safeIterations = max(minimumPBKDF2Iterations, iterations)
        let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let header = buildHeader(
            formatVersion: currentFormatVersion,
            flags: flags,
            iterations: safeIterations,
            salt: salt
        )
        let key = try deriveKey(password: password, salt: salt, iterations: safeIterations)
        let sealedBox = try AES.GCM.seal(plaintext, using: key, authenticating: header)
        guard let combined = sealedBox.combined else {
            throw VelaError.archiveUnsafe(
                stage: "backup_encrypt",
                summary: "Failed to serialize encrypted backup envelope.",
                code: "BACKUP_SEAL_FAILED"
            )
        }

        var output = Data()
        output.reserveCapacity(header.count + combined.count)
        output.append(header)
        output.append(combined)
        return output
    }

    public static func open(
        archiveData: Data,
        password: String
    ) throws -> (formatVersion: UInt16, plaintext: Data) {
        let reader = SafeDataReader(data: archiveData)
        guard reader.count > headerByteLength + 28,
              let magic = reader.slice(at: 0, length: 8),
              magic == envelopeMagic,
              let formatVersion = reader.readUInt16LE(at: 8),
              let iterations = reader.readUInt32LE(at: 12),
              let salt = reader.slice(at: 16, length: 32),
              let headerBytes = reader.slice(at: 0, length: headerByteLength),
              let ciphertextCombined = reader.slice(
                  at: headerByteLength,
                  length: reader.count - headerByteLength
              ) else {
            throw VelaError.archiveUnsafe(
                stage: "backup_decrypt",
                summary: "This file is not a valid Vela encrypted backup archive.",
                code: "BACKUP_INVALID_HEADER"
            )
        }

        // Reject newer unsupported formats BEFORE key derivation or any mutation!
        guard formatVersion >= 1 && formatVersion <= currentFormatVersion else {
            throw VelaError.archiveUnsafe(
                stage: "backup_decrypt",
                summary: "This backup uses newer format version \(formatVersion), which this version of Vela cannot safely restore.",
                code: "BACKUP_UNSUPPORTED_VERSION"
            )
        }

        guard iterations >= minimumPBKDF2Iterations, !password.isEmpty else {
            throw VelaError.credentialInvalid(
                stage: "backup_decrypt",
                summary: "Incorrect backup password. Your original backup archive is unchanged.",
                code: "BACKUP_WRONG_PASSWORD",
                isRetryable: true
            )
        }

        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: ciphertextCombined)
            let plaintext = try AES.GCM.open(sealedBox, using: key, authenticating: headerBytes)
            return (formatVersion, plaintext)
        } catch {
            throw VelaError.credentialInvalid(
                stage: "backup_decrypt",
                summary: "Incorrect backup password or modified archive. Your original backup archive is unchanged.",
                action: "Re-enter the password used when this backup was created.",
                code: "BACKUP_WRONG_PASSWORD",
                isRetryable: true
            )
        }
    }

    private static func buildHeader(
        formatVersion: UInt16,
        flags: UInt16,
        iterations: UInt32,
        salt: Data
    ) -> Data {
        var header = Data()
        header.reserveCapacity(headerByteLength)
        header.append(envelopeMagic)
        var verLE = formatVersion.littleEndian
        var flagsLE = flags.littleEndian
        var iterLE = iterations.littleEndian
        withUnsafeBytes(of: &verLE) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: &flagsLE) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: &iterLE) { header.append(contentsOf: $0) }
        header.append(salt.prefix(32))
        return header
    }

    private static func deriveKey(
        password: String,
        salt: Data,
        iterations: UInt32
    ) throws -> SymmetricKey {
        let keyLength = 32
        let passwordData = Data(password.utf8)
        let passwordCount = passwordData.count
        let saltCount = salt.count
        var derivedBytes = [UInt8](repeating: 0, count: keyLength)
        let status: Int32 = passwordData.withUnsafeBytes { passwordRaw in
            salt.withUnsafeBytes { saltRaw in
                derivedBytes.withUnsafeMutableBytes { keyRaw in
                    guard let passwordPtr = passwordRaw.bindMemory(to: Int8.self).baseAddress,
                          let saltPtr = saltRaw.bindMemory(to: UInt8.self).baseAddress,
                          let keyPtr = keyRaw.bindMemory(to: UInt8.self).baseAddress else {
                        return Int32(kCCParamError)
                    }
                    return CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordPtr,
                        passwordCount,
                        saltPtr,
                        saltCount,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        iterations,
                        keyPtr,
                        keyLength
                    )
                }
            }
        }
        guard status == Int32(kCCSuccess) else {
            throw VelaError.credentialInvalid(
                stage: "backup_kdf",
                summary: "Key derivation failed while securing the backup.",
                code: "BACKUP_KDF_FAILED_\(status)"
            )
        }
        return SymmetricKey(data: derivedBytes)
    }
}
