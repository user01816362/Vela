import Foundation
import VelaCore

public enum CloudAPIKeyStoreError: Error, Sendable, Equatable {
    case emptyAPIKey
    case emptyProviderID
    case invalidStoredEncoding
}

/// Host-only Keychain store for opt-in cloud AI provider API keys.
/// Strictly enforces `.hostOnly` Keychain scope so `VelaLiveProcess` can never access API keys,
/// and tracks configured provider IDs so `RedactionGuard` can scrub every stored secret.
public actor CloudAPIKeyStore {
    public static let defaultService = "app.vela.assistant.apikeys"

    private static let configuredProvidersAccount = "configured_provider_ids"
    private static let providerAccountPrefix = "provider."

    private let vault: KeychainVault
    public nonisolated let service: String

    private var hasLoadedPersistedIndex = false
    private var knownProviderIDs: Set<String> = []
    private var removedProviderIDs: Set<String> = []

    public init(
        vault: KeychainVault = KeychainVault(),
        service: String = CloudAPIKeyStore.defaultService
    ) {
        self.vault = vault
        self.service = service
    }

    /// Creates an in-memory backed store for unit tests and CI without touching the system Keychain.
    public static func inMemory(
        service: String = defaultService,
        storage: InMemoryKeychainStorage = InMemoryKeychainStorage()
    ) -> CloudAPIKeyStore {
        CloudAPIKeyStore(
            vault: KeychainVault(storage: storage, processRole: .hostApp),
            service: service
        )
    }

    public func saveAPIKey(_ apiKey: String, forProviderID providerID: String) async throws {
        let normalizedProviderID = try normalizeProviderID(providerID)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw CloudAPIKeyStoreError.emptyAPIKey
        }

        try await loadIndexIfNeeded()
        try await vault.storeSecret(Data(trimmedKey.utf8), for: secretKey(for: normalizedProviderID))

        removedProviderIDs.remove(normalizedProviderID)
        knownProviderIDs.insert(normalizedProviderID)
        try await persistIndex(snapshot: knownProviderIDs.sorted())
    }

    public func loadAPIKey(forProviderID providerID: String) async throws -> String? {
        let normalizedProviderID = try normalizeProviderID(providerID)
        guard let data = try await vault.loadSecret(for: secretKey(for: normalizedProviderID)) else {
            return nil
        }
        guard let decoded = String(data: data, encoding: .utf8) else {
            throw CloudAPIKeyStoreError.invalidStoredEncoding
        }
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func removeAPIKey(forProviderID providerID: String) async throws {
        let normalizedProviderID = try normalizeProviderID(providerID)
        try await loadIndexIfNeeded()
        try await vault.deleteSecret(for: secretKey(for: normalizedProviderID))

        knownProviderIDs.remove(normalizedProviderID)
        removedProviderIDs.insert(normalizedProviderID)
        try await persistIndex(snapshot: knownProviderIDs.sorted())
    }

    public func configuredProviderIDs() async throws -> Set<String> {
        try await loadIndexIfNeeded()
        return knownProviderIDs
    }

    /// Returns every stored API key string so `RedactionPolicy.customSecretTokens`
    /// always scrubs active cloud keys from outgoing payloads and support reports.
    public func allSecretsForRedaction() async -> [String] {
        let providerIDs: Set<String>
        if let loaded = try? await configuredProviderIDs() {
            providerIDs = loaded
        } else {
            providerIDs = knownProviderIDs
        }

        var seen: Set<String> = []
        var secrets: [String] = []
        for providerID in providerIDs.sorted() {
            if let key = try? await loadAPIKey(forProviderID: providerID),
               !key.isEmpty,
               seen.insert(key).inserted {
                secrets.append(key)
            }
        }
        return secrets
    }

    private func normalizeProviderID(_ rawProviderID: String) throws -> String {
        let normalized = rawProviderID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            throw CloudAPIKeyStoreError.emptyProviderID
        }
        return normalized
    }

    private func secretKey(for providerID: String) -> KeychainItemKey {
        KeychainItemKey(
            service: service,
            account: Self.providerAccountPrefix + providerID,
            scope: .hostOnly
        )
    }

    private var indexKey: KeychainItemKey {
        KeychainItemKey(
            service: service,
            account: Self.configuredProvidersAccount,
            scope: .hostOnly
        )
    }

    private func loadIndexIfNeeded() async throws {
        guard !hasLoadedPersistedIndex else { return }
        let persisted = try await vault.loadCodable([String].self, for: indexKey) ?? []
        if !hasLoadedPersistedIndex {
            knownProviderIDs.formUnion(persisted)
            knownProviderIDs.subtract(removedProviderIDs)
            hasLoadedPersistedIndex = true
        }
    }

    private func persistIndex(snapshot: [String]) async throws {
        if snapshot.isEmpty {
            try await vault.deleteSecret(for: indexKey)
        } else {
            try await vault.storeCodable(snapshot, for: indexKey)
        }
    }
}
