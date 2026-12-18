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
                privacyTextDeclaredBySource: rawApp.privacyDescription,
                screenshotURLs: decodeScreenshots(from: rawApp)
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

    private static func decodeScreenshots(from rawApp: RawAltSourceApp) -> [String] {
        var rawCandidates: [String] = []
        if let legacy = rawApp.screenshotURLs {
            rawCandidates.append(contentsOf: legacy.rawURLs)
        }
        if let v2 = rawApp.screenshots {
            rawCandidates.append(contentsOf: v2.rawURLs)
        }

        var seen: Set<String> = []
        var validatedURLs: [String] = []
        for candidate in rawCandidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let url = URL(string: trimmed),
                  let validated = try? EndpointValidator.validateExternalHTTPS(url) else {
                continue
            }
            let normalized = validated.url.absoluteString
            if seen.insert(normalized).inserted {
                validatedURLs.append(normalized)
            }
        }
        return validatedURLs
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
    let screenshotURLs: RawScreenshotsPayload?
    let screenshots: RawScreenshotsPayload?

    private enum CodingKeys: String, CodingKey {
        case name, bundleIdentifier, developerName, subtitle, localizedDescription
        case iconURL, tintColor, category, platform, beta, version, buildVersion
        case versionDate, versionDescription, downloadURL, size, minOSVersion
        case maxOSVersion, sha256, privacyDescription, versions, permissions
        case screenshotURLs, screenshots
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        developerName = try c.decodeIfPresent(String.self, forKey: .developerName)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        localizedDescription = try c.decodeIfPresent(String.self, forKey: .localizedDescription)
        iconURL = try c.decodeIfPresent(String.self, forKey: .iconURL)
        tintColor = try c.decodeIfPresent(String.self, forKey: .tintColor)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        platform = try c.decodeIfPresent(String.self, forKey: .platform)
        beta = try c.decodeIfPresent(Bool.self, forKey: .beta)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        buildVersion = try c.decodeIfPresent(String.self, forKey: .buildVersion)
        versionDate = try c.decodeIfPresent(String.self, forKey: .versionDate)
        versionDescription = try c.decodeIfPresent(String.self, forKey: .versionDescription)
        downloadURL = try c.decodeIfPresent(String.self, forKey: .downloadURL)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        minOSVersion = try c.decodeIfPresent(String.self, forKey: .minOSVersion)
        maxOSVersion = try c.decodeIfPresent(String.self, forKey: .maxOSVersion)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        privacyDescription = try c.decodeIfPresent(String.self, forKey: .privacyDescription)
        versions = try c.decodeIfPresent([RawAltSourceVersion].self, forKey: .versions)
        permissions = try c.decodeIfPresent([RawAltSourcePermission].self, forKey: .permissions)
        // Malformed screenshot entries never fail the whole feed.
        screenshotURLs = try? c.decodeIfPresent(RawScreenshotsPayload.self, forKey: .screenshotURLs)
        screenshots = try? c.decodeIfPresent(RawScreenshotsPayload.self, forKey: .screenshots)
    }
}

private struct RawScreenshotEntry: Decodable {
    let urlString: String?

    private enum CodingKeys: String, CodingKey {
        case imageURL
        case url
    }

    init(from decoder: any Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            self.urlString = raw
            return
        }
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            let image = try? container.decodeIfPresent(String.self, forKey: .imageURL)
            let fallback = try? container.decodeIfPresent(String.self, forKey: .url)
            self.urlString = image ?? fallback
            return
        }
        self.urlString = nil
    }
}

private struct RawScreenshotsPayload: Decodable {
    let rawURLs: [String]

    init(from decoder: any Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let items = try? single.decode([RawScreenshotEntry].self) {
            self.rawURLs = items.compactMap(\.urlString)
            return
        }
        if let single = try? decoder.singleValueContainer(),
           let grouped = try? single.decode([String: [RawScreenshotEntry]].self) {
            let orderedKeys = grouped.keys.sorted { lhs, rhs in
                let lp = Self.devicePriority(lhs)
                let rp = Self.devicePriority(rhs)
                if lp != rp { return lp < rp }
                return lhs.lowercased() < rhs.lowercased()
            }
            var collected: [String] = []
            for key in orderedKeys {
                if let entries = grouped[key] {
                    collected.append(contentsOf: entries.compactMap(\.urlString))
                }
            }
            self.rawURLs = collected
            return
        }
        self.rawURLs = []
    }

    private static func devicePriority(_ key: String) -> Int {
        switch key.lowercased() {
        case "iphone": 0
        case "ipad": 1
        default: 2
        }
    }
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
