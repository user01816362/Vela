import Foundation
import VelaCore

/// Parses AltStore-compatible v1 and v2 JSON source feeds into typed `AltSourceFeed` values.
public enum AltSourceFeedParser: Sendable {
    public static func parse(
        _ data: Data,
        sourceID: String,
        feedURL: URL,
        domain: String,
        refreshedAt: Date = Date()
    ) throws -> AltSourceFeed {
        let rawFeed: RawAltSourceFeed
        do {
            rawFeed = try JSONDecoder().decode(RawAltSourceFeed.self, from: data)
        } catch {
            throw VelaError.archiveUnsafe(
                stage: "source_parse",
                summary: "The source feed returned invalid or unreadable JSON.",
                code: "SOURCE_INVALID_JSON"
            )
        }

        guard let feedName = rawFeed.name?.trimmingCharacters(in: .whitespacesAndNewlines), !feedName.isEmpty else {
            throw VelaError.archiveUnsafe(
                stage: "source_parse",
                summary: "The source feed is missing a valid name.",
                code: "SOURCE_MISSING_NAME"
            )
        }

        let listings = (rawFeed.apps ?? []).compactMap { rawApp -> SourceAppListing? in
            guard let bundleID = rawApp.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !bundleID.isEmpty,
                  let name = rawApp.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else {
                return nil
            }
            return SourceAppListing(
                sourceID: sourceID,
                sourceDomain: domain,
                bundleIdentifier: bundleID,
                name: name,
                developerName: rawApp.developerName ?? feedName,
                subtitle: rawApp.subtitle,
                localizedDescription: rawApp.localizedDescription,
                iconURL: rawApp.iconURL.flatMap(URL.init(string:)),
                tintColorHex: rawApp.tintColor,
                category: rawApp.category,
                versions: decodeVersions(from: rawApp),
                permissions: decodePermissions(from: rawApp),
                privacyTextDeclaredBySource: rawApp.privacyDescription
            )
        }

        let news = (rawFeed.news ?? []).compactMap { item -> SourceNewsEntry? in
            guard let title = item.title, !title.isEmpty else { return nil }
            return SourceNewsEntry(
                id: item.identifier ?? "\(sourceID)-\(title)",
                title: title,
                caption: item.caption ?? "",
                dateString: item.date,
                appID: item.appID,
                url: item.url.flatMap(URL.init(string:)),
                notify: item.notify ?? false
            )
        }

        return AltSourceFeed(
            id: sourceID,
            feedURL: feedURL,
            domain: domain,
            name: feedName,
            subtitle: rawFeed.subtitle,
            iconURL: rawFeed.iconURL.flatMap(URL.init(string:)),
            apps: listings,
            news: news,
            lastSuccessfulRefreshAt: refreshedAt,
            lastAttemptedAt: refreshedAt
        )
    }

    private static func decodeVersions(from rawApp: RawAltSourceApp) -> [SourceVersionEntry] {
        if let rawVersions = rawApp.versions, !rawVersions.isEmpty {
            return rawVersions.compactMap { v -> SourceVersionEntry? in
                guard let version = v.version, !version.isEmpty else { return nil }
                let channel = v.channel ?? ((v.beta == true) ? "beta" : "stable")
                let platform = ReleasePlatform.parse(v.platform ?? rawApp.platform)
                return SourceVersionEntry(
                    version: version,
                    buildVersion: v.buildVersion,
                    dateString: v.date,
                    parsedDate: parseISODate(v.date),
                    localizedDescription: v.localizedDescription,
                    downloadURL: v.downloadURL.flatMap(URL.init(string:)),
                    size: v.size,
                    minOSVersion: v.minOSVersion,
                    maxOSVersion: v.maxOSVersion,
                    sha256: v.sha256,
                    channel: channel,
                    platform: platform
                )
            }
        }
        guard let flatVersion = rawApp.version, !flatVersion.isEmpty else { return [] }
        return [
            SourceVersionEntry(
                version: flatVersion,
                buildVersion: rawApp.buildVersion,
                dateString: rawApp.versionDate,
                parsedDate: parseISODate(rawApp.versionDate),
                localizedDescription: rawApp.versionDescription,
                downloadURL: rawApp.downloadURL.flatMap(URL.init(string:)),
                size: rawApp.size,
                minOSVersion: rawApp.minOSVersion,
                maxOSVersion: rawApp.maxOSVersion,
                sha256: rawApp.sha256,
                channel: (rawApp.beta == true) ? "beta" : "stable",
                platform: ReleasePlatform.parse(rawApp.platform)
            ),
        ]
    }

    private static func decodePermissions(from rawApp: RawAltSourceApp) -> [SourceAppPermission] {
        (rawApp.permissions ?? []).compactMap { perm -> SourceAppPermission? in
            guard let name = perm.name ?? perm.type, !name.isEmpty else { return nil }
            return SourceAppPermission(
                type: perm.type ?? "entitlement",
                name: name,
                usageDescription: perm.usageDescription
            )
        }
    }

    private static func parseISODate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = iso.date(from: raw) { return parsed }
        iso.formatOptions = [.withInternetDateTime]
        if let parsed = iso.date(from: raw) { return parsed }
        iso.formatOptions = [.withFullDate]
        return iso.date(from: raw)
    }
}

private struct RawAltSourceFeed: Decodable {
    let name: String?
    let subtitle: String?
    let iconURL: String?
    let apps: [RawAltSourceApp]?
    let news: [RawAltSourceNews]?
}

private struct RawAltSourceApp: Decodable {
    let name: String?
    let bundleIdentifier: String?
    let developerName: String?
    let subtitle: String?
    let localizedDescription: String?
    let iconURL: String?
    let tintColor: String?
    let category: String?
    let platform: String?
    let beta: Bool?
    let version: String?
    let buildVersion: String?
    let versionDate: String?
    let versionDescription: String?
    let downloadURL: String?
    let size: Int64?
    let minOSVersion: String?
    let maxOSVersion: String?
    let sha256: String?
    let privacyDescription: String?
    let versions: [RawAltSourceVersion]?
    let permissions: [RawAltSourcePermission]?
}

private struct RawAltSourceVersion: Decodable {
    let version: String?
    let buildVersion: String?
    let date: String?
    let localizedDescription: String?
    let downloadURL: String?
    let size: Int64?
    let minOSVersion: String?
    let maxOSVersion: String?
    let sha256: String?
    let channel: String?
    let beta: Bool?
    let platform: String?
}

private struct RawAltSourcePermission: Decodable {
    let type: String?
    let name: String?
    let usageDescription: String?
}

private struct RawAltSourceNews: Decodable {
    let identifier: String?
    let title: String?
    let caption: String?
    let date: String?
    let appID: String?
    let url: String?
    let notify: Bool?
}
