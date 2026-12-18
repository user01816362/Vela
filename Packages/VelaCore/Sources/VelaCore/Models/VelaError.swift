import Foundation

public enum VelaErrorCategory: String, Sendable, Codable, Hashable, CaseIterable {
    case archiveUnsafe
    case insufficientStorage
    case networkBlocked
    case credentialMissing
    case credentialInvalid
    case entitlementMismatch
    case capacityExhausted
    case backupRequired
    case restoreIncomplete
    case guestIsolationBlocked
    case fairPlayEncrypted
    case cancelled
    case unknown
}

public struct VelaError: Error, Sendable, Codable, Hashable, CustomStringConvertible, LocalizedError {
    public let category: VelaErrorCategory
    public let stage: String
    public let userSummary: String
    public let correctiveAction: String
    public let technicalCode: String
    public let isRetryable: Bool

    public init(
        category: VelaErrorCategory,
        stage: String,
        userSummary: String,
        correctiveAction: String,
        technicalCode: String,
        isRetryable: Bool = false
    ) {
        self.category = category
        self.stage = stage
        self.userSummary = userSummary
        self.correctiveAction = correctiveAction
        self.technicalCode = technicalCode
        self.isRetryable = isRetryable
    }

    public var description: String {
        "[\(category.rawValue):\(technicalCode)@\(stage)] \(userSummary)"
    }

    public var errorDescription: String? {
        userSummary
    }

    public var recoverySuggestion: String? {
        correctiveAction
    }

    public static func archiveUnsafe(
        stage: String = "archive_validation",
        summary: String,
        code: String
    ) -> VelaError {
        VelaError(
            category: .archiveUnsafe,
            stage: stage,
            userSummary: summary,
            correctiveAction: "Verify the package source and choose a valid IPA archive.",
            technicalCode: code,
            isRetryable: false
        )
    }

    public static func insufficientStorage(
        stage: String = "storage_check",
        requiredBytes: Int64,
        availableBytes: Int64
    ) -> VelaError {
        let requiredMB = max(1, requiredBytes / (1024 * 1024))
        let availableMB = max(0, availableBytes / (1024 * 1024))
        return VelaError(
            category: .insufficientStorage,
            stage: stage,
            userSummary: "Not enough free storage (\(availableMB) MB available, \(requiredMB) MB needed).",
            correctiveAction: "Free space on this device and try again.",
            technicalCode: "INSUFFICIENT_STORAGE",
            isRetryable: true
        )
    }

    public static func networkBlocked(
        stage: String = "endpoint_validation",
        summary: String,
        code: String
    ) -> VelaError {
        VelaError(
            category: .networkBlocked,
            stage: stage,
            userSummary: summary,
            correctiveAction: "Use a trusted HTTPS source on a public host.",
            technicalCode: code,
            isRetryable: false
        )
    }

    public static func credentialMissing(
        stage: String,
        summary: String,
        action: String = "Import or choose a signing identity with its private key.",
        code: String = "CREDENTIAL_MISSING"
    ) -> VelaError {
        VelaError(
            category: .credentialMissing,
            stage: stage,
            userSummary: summary,
            correctiveAction: action,
            technicalCode: code,
            isRetryable: false
        )
    }

    public static func credentialInvalid(
        stage: String,
        summary: String,
        action: String = "Verify the password and signing identity, then try again.",
        code: String = "CREDENTIAL_INVALID",
        isRetryable: Bool = false
    ) -> VelaError {
        VelaError(
            category: .credentialInvalid,
            stage: stage,
            userSummary: summary,
            correctiveAction: action,
            technicalCode: code,
            isRetryable: isRetryable
        )
    }

    public static func fairPlayEncrypted(stage: String = "archive_validation") -> VelaError {
        VelaError(
            category: .fairPlayEncrypted,
            stage: stage,
            userSummary: "This package is protected by FairPlay encryption and cannot be re-signed or run inside Vela.",
            correctiveAction: "Install it through the App Store or TestFlight, or use an unencrypted build you own.",
            technicalCode: "FAIRPLAY_ENCRYPTED",
            isRetryable: false
        )
    }
}
