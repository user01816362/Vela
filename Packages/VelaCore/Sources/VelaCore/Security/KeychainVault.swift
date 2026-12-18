import Foundation
import Security

public enum KeychainProcessRole: String, Sendable, Codable, Hashable, CaseIterable {
    case hostApp
    case liveProcessExtension
}

public enum KeychainScope: Sendable, Codable, Hashable {
    case hostOnly
    case sharedExtension
    case guestCredentialSlot(Int)

    public func accessGroupIdentifier(teamPrefix: String, baseIdentifier: String) -> String {
        let normalizedPrefix = teamPrefix.hasSuffix(".") ? String(teamPrefix.dropLast()) : teamPrefix
        let normalizedBase = baseIdentifier.hasPrefix(".") ? String(baseIdentifier.dropFirst()) : baseIdentifier
        let qualifiedBase = normalizedPrefix.isEmpty ? normalizedBase : "\(normalizedPrefix).\(normalizedBase)"
        switch self {
        case .hostOnly:
            return "\(qualifiedBase).host"
        case .sharedExtension:
            return "\(qualifiedBase).shared"
        case .guestCredentialSlot(let slot):
            return "\(qualifiedBase).shared.\(slot)"
        }
    }
}

public struct KeychainItemKey: Sendable, Codable, Hashable {
    public let service: String
    public let account: String
    public let accessGroup: String?
    public let scope: KeychainScope

    public init(
        service: String,
        account: String,
        accessGroup: String? = nil,
        scope: KeychainScope = .hostOnly
    ) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
        self.scope = scope
    }
}

public protocol KeychainStorageProtocol: Sendable {
    func write(_ data: Data, for key: KeychainItemKey) async throws
    func read(for key: KeychainItemKey) async throws -> Data?
    func delete(for key: KeychainItemKey) async throws
    func exists(for key: KeychainItemKey) async throws -> Bool
}

public actor SystemKeychainStorage: KeychainStorageProtocol {
    public init() {}

    public func write(_ data: Data, for key: KeychainItemKey) async throws {
        try validateKey(key)
        var query = baseQuery(for: key)
        var addAttributes = query
        addAttributes[kSecValueData as String] = data
        addAttributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(addAttributes as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            let updateAttributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            query[kSecReturnData as String] = nil
            let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw failClosedError(stage: "keychain_update", status: updateStatus)
            }
            return
        }

        throw failClosedError(stage: "keychain_write", status: addStatus)
    }

    public func read(for key: KeychainItemKey) async throws -> Data? {
        try validateKey(key)
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw failClosedError(stage: "keychain_read", status: status)
        }
        guard let data = result as? Data else {
            throw VelaError.credentialInvalid(
                stage: "keychain_read",
                summary: "Secure storage returned an unexpected payload type.",
                code: "KEYCHAIN_PAYLOAD_TYPE_MISMATCH"
            )
        }
        return data
    }

    public func delete(for key: KeychainItemKey) async throws {
        try validateKey(key)
        let query = baseQuery(for: key)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw failClosedError(stage: "keychain_delete", status: status)
        }
    }

    public func exists(for key: KeychainItemKey) async throws -> Bool {
        try validateKey(key)
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = kCFBooleanFalse
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecSuccess {
            return true
        }
        if status == errSecItemNotFound {
            return false
        }
        throw failClosedError(stage: "keychain_exists", status: status)
    }

    private func baseQuery(for key: KeychainItemKey) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: key.service,
            kSecAttrAccount as String: key.account,
        ]
        if let accessGroup = key.accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup as String] = accessGroup
            #if os(macOS)
            query[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue
            #endif
        }
        return query
    }

    private func validateKey(_ key: KeychainItemKey) throws {
        guard !key.service.isEmpty, !key.account.isEmpty else {
            throw VelaError.credentialInvalid(
                stage: "keychain_validate",
                summary: "Secure storage key identifiers cannot be empty.",
                code: "KEYCHAIN_EMPTY_IDENTIFIER"
            )
        }
    }

    private func failClosedError(stage: String, status: OSStatus) -> VelaError {
        VelaError.credentialInvalid(
            stage: stage,
            summary: "Secure Keychain access failed and Vela refused to fall back to insecure storage.",
            action: "Unlock the device and verify Keychain access permissions, then try again.",
            code: "KEYCHAIN_OSSTATUS_\(status)"
        )
    }
}

public actor InMemoryKeychainStorage: KeychainStorageProtocol {
    private var store: [KeychainItemKey: Data] = [:]
    private var simulatedFailureStatus: OSStatus?

    public init(simulatedFailureStatus: OSStatus? = nil) {
        self.simulatedFailureStatus = simulatedFailureStatus
    }

    public func setSimulatedFailure(_ status: OSStatus?) {
        self.simulatedFailureStatus = status
    }

    public func allStoredKeys() -> [KeychainItemKey] {
        Array(store.keys)
    }

    public func write(_ data: Data, for key: KeychainItemKey) async throws {
        try checkSimulatedFailure(stage: "keychain_write")
        guard !key.service.isEmpty, !key.account.isEmpty else {
            throw VelaError.credentialInvalid(
                stage: "keychain_write",
                summary: "Secure storage key identifiers cannot be empty.",
                code: "KEYCHAIN_EMPTY_IDENTIFIER"
            )
        }
        store[key] = Data(data)
    }

    public func read(for key: KeychainItemKey) async throws -> Data? {
        try checkSimulatedFailure(stage: "keychain_read")
        return store[key]
    }

    public func delete(for key: KeychainItemKey) async throws {
        try checkSimulatedFailure(stage: "keychain_delete")
        store.removeValue(forKey: key)
    }

    public func exists(for key: KeychainItemKey) async throws -> Bool {
        try checkSimulatedFailure(stage: "keychain_exists")
        return store[key] != nil
    }

    private func checkSimulatedFailure(stage: String) throws {
        if let status = simulatedFailureStatus, status != errSecSuccess {
            throw VelaError.credentialInvalid(
                stage: stage,
                summary: "Secure Keychain access failed and Vela refused to fall back to insecure storage.",
                action: "Unlock the device and try again.",
                code: "KEYCHAIN_OSSTATUS_\(status)"
            )
        }
    }
}

/// Fail-closed Keychain coordinator enforcing process boundaries between the host app
/// and least-privilege extensions (`VelaLiveProcess`).
public actor KeychainVault {
    private let storage: any KeychainStorageProtocol
    public nonisolated let processRole: KeychainProcessRole
    public nonisolated let appIdentifierPrefix: String?
    public nonisolated let baseBundleIdentifier: String?

    public init(
        storage: any KeychainStorageProtocol = SystemKeychainStorage(),
        processRole: KeychainProcessRole = .hostApp,
        appIdentifierPrefix: String? = nil,
        baseBundleIdentifier: String? = nil
    ) {
        self.storage = storage
        self.processRole = processRole
        self.appIdentifierPrefix = appIdentifierPrefix
        self.baseBundleIdentifier = baseBundleIdentifier
    }

    public nonisolated func resolvedAccessGroup(for scope: KeychainScope) -> String? {
        guard let prefix = appIdentifierPrefix?.trimmingCharacters(in: .whitespacesAndNewlines),
              !prefix.isEmpty,
              let base = baseBundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !base.isEmpty else {
            return nil
        }
        return scope.accessGroupIdentifier(teamPrefix: prefix, baseIdentifier: base)
    }

    public func storeSecret(_ data: Data, for key: KeychainItemKey) async throws {
        try enforceProcessBoundary(for: key.scope, stage: "keychain_store")
        try await storage.write(data, for: resolvedKey(key))
    }

    public func loadSecret(for key: KeychainItemKey) async throws -> Data? {
        try enforceProcessBoundary(for: key.scope, stage: "keychain_load")
        return try await storage.read(for: resolvedKey(key))
    }

    public func deleteSecret(for key: KeychainItemKey) async throws {
        try enforceProcessBoundary(for: key.scope, stage: "keychain_delete")
        try await storage.delete(for: resolvedKey(key))
    }

    public func containsSecret(for key: KeychainItemKey) async throws -> Bool {
        try enforceProcessBoundary(for: key.scope, stage: "keychain_exists")
        return try await storage.exists(for: resolvedKey(key))
    }

    public func storeCodable<T: Encodable & Sendable>(_ value: T, for key: KeychainItemKey) async throws {
        try enforceProcessBoundary(for: key.scope, stage: "keychain_store_codable")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        try await storage.write(data, for: resolvedKey(key))
    }

    public func loadCodable<T: Decodable & Sendable>(_ type: T.Type, for key: KeychainItemKey) async throws -> T? {
        try enforceProcessBoundary(for: key.scope, stage: "keychain_load_codable")
        guard let data = try await storage.read(for: resolvedKey(key)) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    private func resolvedKey(_ key: KeychainItemKey) -> KeychainItemKey {
        if let explicit = key.accessGroup, !explicit.isEmpty {
            return key
        }
        guard let computedGroup = resolvedAccessGroup(for: key.scope) else {
            return key
        }
        return KeychainItemKey(
            service: key.service,
            account: key.account,
            accessGroup: computedGroup,
            scope: key.scope
        )
    }

    private func enforceProcessBoundary(for scope: KeychainScope, stage: String) throws {
        if processRole == .liveProcessExtension, case .hostOnly = scope {
            throw VelaError(
                category: .guestIsolationBlocked,
                stage: stage,
                userSummary: "VelaLiveProcess is not permitted to access host-only credentials.",
                correctiveAction: "Keep host-only Keychain items restricted to the Vela host target.",
                technicalCode: "KEYCHAIN_HOST_BOUNDARY_VIOLATION",
                isRetryable: false
            )
        }
        if case .guestCredentialSlot(let slot) = scope, !(1...127).contains(slot) {
            throw VelaError(
                category: .guestIsolationBlocked,
                stage: stage,
                userSummary: "Credential slot \(slot) is outside the valid shared range (1–127).",
                correctiveAction: "Use an allocated shared credential group.",
                technicalCode: "KEYCHAIN_INVALID_SLOT",
                isRetryable: false
            )
        }
    }
}
