import Foundation
import VelaCore

public enum ReleasePlatform: String, Sendable, Codable, Hashable, CaseIterable {
    case iOS
    case iPadOS
    case tvOS
    case visionOS
    case macOS
    case unknown

    public var isIOSFamily: Bool {
        self == .iOS || self == .iPadOS
    }

    public static func parse(_ raw: String?) -> ReleasePlatform {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return .iOS
        }
        if normalized.contains("appletv") || normalized.contains("tvos") {
            return .tvOS
        }
        if normalized.contains("visionos") || normalized.contains("xros") {
            return .visionOS
        }
        if normalized.contains("macos") || normalized.contains("macosx") {
            return .macOS
        }
        if normalized.contains("ipados") {
            return .iPadOS
        }
        if normalized.contains("iphone") || normalized.contains("ios") {
            return .iOS
        }
        return .unknown
    }
}

public struct SourceAppPermission: Sendable, Codable, Hashable {
    public let type: String
    public let name: String
    public let usageDescription: String?

    public init(type: String, name: String, usageDescription: String? = nil) {
        self.type = type
        self.name = name
        self.usageDescription = usageDescription
    }
}

public struct SourceVersionEntry: Sendable, Codable, Hashable {
    public let version: String
    public let buildVersion: String?
    public let dateString: String?
    public let parsedDate: Date?
    public let localizedDescription: String?
    public let downloadURL: URL?
    public let size: Int64?
    public let minOSVersion: String?
    public let maxOSVersion: String?
    public let sha256: String?
    public let channel: String
    public let platform: ReleasePlatform

    public init(
        version: String,
        buildVersion: String? = nil,
        dateString: String? = nil,
        parsedDate: Date? = nil,
        localizedDescription: String? = nil,
        downloadURL: URL? = nil,
        size: Int64? = nil,
        minOSVersion: String? = nil,
        maxOSVersion: String? = nil,
        sha256: String? = nil,
        channel: String = "stable",
        platform: ReleasePlatform = .iOS
    ) {
        self.version = version
        self.buildVersion = buildVersion?.isEmpty == true ? nil : buildVersion
        self.dateString = dateString
        self.parsedDate = parsedDate
        self.localizedDescription = localizedDescription
        self.downloadURL = downloadURL
        self.size = size
        self.minOSVersion = minOSVersion
        self.maxOSVersion = maxOSVersion
        self.sha256 = sha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.channel = channel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.platform = platform
    }

    /// Displays `"2.4 (83)"` when build is known, or `"2.4 (unknown)"` when build number is absent.
    public var displayVersionWithBuild: String {
        if let buildVersion, !buildVersion.isEmpty {
            return "\(version) (\(buildVersion))"
        }
        return "\(version) (unknown)"
    }
}

public struct SourceAppListing: Identifiable, Sendable, Codable, Hashable {
    public var id: String { "\(sourceID)::\(bundleIdentifier)" }
    public let sourceID: String
    public let sourceDomain: String
    public let bundleIdentifier: String
    public let name: String
    public let developerName: String
    public let subtitle: String?
    public let localizedDescription: String?
    public let iconURL: URL?
    public let tintColorHex: String?
    public let category: String?
    public let versions: [SourceVersionEntry]
    public let permissions: [SourceAppPermission]
    public let privacyTextDeclaredBySource: String?

    public init(
        sourceID: String,
        sourceDomain: String,
        bundleIdentifier: String,
        name: String,
        developerName: String,
        subtitle: String? = nil,
        localizedDescription: String? = nil,
        iconURL: URL? = nil,
        tintColorHex: String? = nil,
        category: String? = nil,
        versions: [SourceVersionEntry] = [],
        permissions: [SourceAppPermission] = [],
        privacyTextDeclaredBySource: String? = nil
    ) {
        self.sourceID = sourceID
        self.sourceDomain = sourceDomain.lowercased()
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.developerName = developerName
        self.subtitle = subtitle
        self.localizedDescription = localizedDescription
        self.iconURL = iconURL
        self.tintColorHex = tintColorHex
        self.category = category
        self.versions = versions
        self.permissions = permissions
        self.privacyTextDeclaredBySource = privacyTextDeclaredBySource
    }
}

public struct SourceNewsEntry: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let title: String
    public let caption: String
    public let dateString: String?
    public let appID: String?
    public let url: URL?
    public let notify: Bool

    public init(
        id: String,
        title: String,
        caption: String,
        dateString: String? = nil,
        appID: String? = nil,
        url: URL? = nil,
        notify: Bool = false
    ) {
        self.id = id
        self.title = title
        self.caption = caption
        self.dateString = dateString
        self.appID = appID
        self.url = url
        self.notify = notify
    }
}

public struct SourceFolder: Identifiable, Sendable, Codable, Hashable {
    public let id: UUID
    public var name: String
    public var sourceIDs: [String]

    public init(id: UUID = UUID(), name: String, sourceIDs: [String] = []) {
        self.id = id
        self.name = name
        self.sourceIDs = sourceIDs
    }
}

public struct AltSourceFeed: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let feedURL: URL
    public let domain: String
    public let name: String
    public let subtitle: String?
    public let iconURL: URL?
    public let apps: [SourceAppListing]
    public let news: [SourceNewsEntry]
    public var lastSuccessfulRefreshAt: Date?
    public var lastAttemptedAt: Date?

    public init(
        id: String,
        feedURL: URL,
        domain: String,
        name: String,
        subtitle: String? = nil,
        iconURL: URL? = nil,
        apps: [SourceAppListing] = [],
        news: [SourceNewsEntry] = [],
        lastSuccessfulRefreshAt: Date? = nil,
        lastAttemptedAt: Date? = nil
    ) {
        self.id = id
        self.feedURL = feedURL
        self.domain = domain.lowercased()
        self.name = name
        self.subtitle = subtitle
        self.iconURL = iconURL
        self.apps = apps
        self.news = news
        self.lastSuccessfulRefreshAt = lastSuccessfulRefreshAt
        self.lastAttemptedAt = lastAttemptedAt
    }
}

public struct SourceFailureRecord: Sendable, Codable, Hashable {
    public let sourceID: String
    public let sourceName: String
    public let error: VelaError

    public init(sourceID: String, sourceName: String, error: VelaError) {
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.error = error
    }
}

/// Aggregated batch refresh outcome supporting partial success reporting
/// (`"3 updated · 2 need attention"`) and retry-failed-only workflows (P8).
public struct SourceBatchRefreshResult: Sendable, Codable, Hashable {
    public let updatedSourceIDs: [String]
    public let failedSources: [SourceFailureRecord]

    public init(
        updatedSourceIDs: [String],
        failedSources: [SourceFailureRecord]
    ) {
        self.updatedSourceIDs = updatedSourceIDs
        self.failedSources = failedSources
    }

    public var updatedCount: Int {
        updatedSourceIDs.count
    }

    public var failedCount: Int {
        failedSources.count
    }

    public var retryableSourceIDs: [String] {
        failedSources.map(\.sourceID)
    }

    public var summaryText: String {
        if updatedCount > 0 && failedCount > 0 {
            return "\(updatedCount) updated · \(failedCount) need attention"
        }
        if failedCount > 0 {
            return "\(failedCount) need attention"
        }
        return "\(updatedCount) updated"
    }
}
