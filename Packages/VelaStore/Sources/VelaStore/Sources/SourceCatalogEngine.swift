import Foundation
import VelaCore

public protocol SourceFeedFetcher: Sendable {
    func fetchFeedData(from url: URL) async throws -> Data
}

public struct RegisteredSourceDescriptor: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let feedURL: URL
    public let domain: String
    public var displayName: String

    public init(id: String, feedURL: URL, domain: String, displayName: String) {
        self.id = id
        self.feedURL = feedURL
        self.domain = domain.lowercased()
        self.displayName = displayName
    }
}

/// Manages AltStore-compatible HTTPS JSON source feeds, retains last known-good catalogs
/// across transient errors or malformed JSON, separates `lastSuccessfulRefreshAt` from
/// `lastAttemptedAt`, and aggregates partial batch refresh outcomes for retry-failed-only (P8).
public actor SourceCatalogEngine {
    private let fetcher: any SourceFeedFetcher
    private let fileStore: AtomicFileStore?
    private var registeredSources: [String: RegisteredSourceDescriptor] = [:]
    private var feeds: [String: AltSourceFeed] = [:]
    private var folders: [UUID: SourceFolder] = [:]
    private var lastAttemptTimestamps: [String: Date] = [:]

    public init(
        fetcher: any SourceFeedFetcher,
        fileStore: AtomicFileStore? = nil
    ) {
        self.fetcher = fetcher
        self.fileStore = fileStore
    }

    /// Registers a source after enforcing HTTPS + SSRF safety via `EndpointValidator`.
    @discardableResult
    public func registerSource(
        id: String,
        feedURL: URL,
        displayName: String? = nil
    ) throws -> RegisteredSourceDescriptor {
        let validated = try EndpointValidator.validateExternalHTTPS(feedURL)
        let descriptor = RegisteredSourceDescriptor(
            id: id,
            feedURL: validated.url,
            domain: validated.host,
            displayName: displayName ?? validated.host
        )
        registeredSources[id] = descriptor
        return descriptor
    }

    public func removeSource(id: String) {
        registeredSources.removeValue(forKey: id)
        feeds.removeValue(forKey: id)
        lastAttemptTimestamps.removeValue(forKey: id)
        for folderID in folders.keys {
            folders[folderID]?.sourceIDs.removeAll { $0 == id }
        }
    }

    public func allRegisteredSources() -> [RegisteredSourceDescriptor] {
        registeredSources.values.sorted { $0.id < $1.id }
    }

    public func feed(id: String) -> AltSourceFeed? {
        feeds[id]
    }

    public func allFeeds() -> [AltSourceFeed] {
        feeds.values.sorted { $0.id < $1.id }
    }

    public func lastAttemptedAt(for sourceID: String) -> Date? {
        lastAttemptTimestamps[sourceID] ?? feeds[sourceID]?.lastAttemptedAt
    }

    public func createFolder(name: String, sourceIDs: [String] = []) -> SourceFolder {
        let folder = SourceFolder(name: name, sourceIDs: sourceIDs)
        folders[folder.id] = folder
        return folder
    }

    public func assignSource(_ sourceID: String, toFolder folderID: UUID) {
        guard var folder = folders[folderID] else { return }
        if !folder.sourceIDs.contains(sourceID) {
            folder.sourceIDs.append(sourceID)
            folders[folderID] = folder
        }
    }

    public func allFolders() -> [SourceFolder] {
        folders.values.sorted { $0.name < $1.name }
    }

    /// Returns all feed listings matching an exact bundle identifier without merging unrelated publishers.
    public func listings(forBundleIdentifier bundleID: String) -> [SourceAppListing] {
        feeds.values
            .flatMap(\.apps)
            .filter { $0.bundleIdentifier == bundleID }
            .sorted { lhs, rhs in
                if lhs.sourceDomain != rhs.sourceDomain {
                    return lhs.sourceDomain < rhs.sourceDomain
                }
                return lhs.sourceID < rhs.sourceID
            }
    }

    /// Refreshes a single source feed. If fetching or JSON decoding fails, preserves the previous
    /// known-good catalog while updating `lastAttemptedAt` separately from `lastSuccessfulRefreshAt`.
    public func refreshSource(id: String, now: Date = Date()) async -> Result<AltSourceFeed, VelaError> {
        guard let descriptor = registeredSources[id] else {
            return .failure(
                VelaError.networkBlocked(
                    stage: "source_refresh",
                    summary: "Source '\(id)' is not registered.",
                    code: "SOURCE_NOT_REGISTERED"
                )
            )
        }

        lastAttemptTimestamps[id] = now
        if var existing = feeds[id] {
            existing.lastAttemptedAt = now
            feeds[id] = existing
        }

        do {
            _ = try EndpointValidator.validateExternalHTTPS(descriptor.feedURL)
            let data = try await fetcher.fetchFeedData(from: descriptor.feedURL)
            guard registeredSources[id] != nil else {
                return .failure(
                    VelaError.networkBlocked(
                        stage: "source_refresh",
                        summary: "Source '\(id)' was removed before refresh completed.",
                        code: "SOURCE_REMOVED_DURING_REFRESH"
                    )
                )
            }
            let parsed = try AltSourceFeedParser.parse(
                data,
                sourceID: descriptor.id,
                feedURL: descriptor.feedURL,
                domain: descriptor.domain,
                refreshedAt: now
            )
            feeds[id] = parsed
            registeredSources[id]?.displayName = parsed.name
            if let fileStore {
                let fileName = SafePath.sanitizeDisplayFilename(id, fallback: "source")
                try? await fileStore.save(parsed, to: "Sources/\(fileName).json")
            }
            return .success(parsed)
        } catch let velaError as VelaError {
            return .failure(velaError)
        } catch {
            return .failure(
                VelaError(
                    category: .networkBlocked,
                    stage: "source_refresh",
                    userSummary: "Could not refresh \(descriptor.displayName). The previously saved catalog is still available.",
                    correctiveAction: "Check your connection and retry this source.",
                    technicalCode: "SOURCE_REFRESH_FAILED",
                    isRetryable: true
                )
            )
        }
    }

    /// Refreshes independent sources without failing the whole batch when individual sources fail,
    /// returning `"3 updated · 2 need attention"` (P8).
    public func refreshBatch(
        sourceIDs: [String]? = nil,
        now: Date = Date()
    ) async -> SourceBatchRefreshResult {
        let targets = sourceIDs ?? registeredSources.keys.sorted()
        var updated: [String] = []
        var failed: [SourceFailureRecord] = []

        for sourceID in targets {
            let result = await refreshSource(id: sourceID, now: now)
            switch result {
            case .success:
                updated.append(sourceID)
            case .failure(let error):
                let name = registeredSources[sourceID]?.displayName ?? sourceID
                failed.append(SourceFailureRecord(sourceID: sourceID, sourceName: name, error: error))
            }
        }

        return SourceBatchRefreshResult(updatedSourceIDs: updated, failedSources: failed)
    }

    /// Retries ONLY failed sources from a prior batch without re-fetching succeeded sources (P8).
    public func retryFailed(
        from previous: SourceBatchRefreshResult,
        now: Date = Date()
    ) async -> SourceBatchRefreshResult {
        guard !previous.retryableSourceIDs.isEmpty else {
            return SourceBatchRefreshResult(updatedSourceIDs: [], failedSources: [])
        }
        return await refreshBatch(sourceIDs: previous.retryableSourceIDs, now: now)
    }

    public static func parseAltSourceJSON(
        _ data: Data,
        sourceID: String,
        feedURL: URL,
        domain: String,
        refreshedAt: Date = Date()
    ) throws -> AltSourceFeed {
        try AltSourceFeedParser.parse(
            data,
            sourceID: sourceID,
            feedURL: feedURL,
            domain: domain,
            refreshedAt: refreshedAt
        )
    }
}
