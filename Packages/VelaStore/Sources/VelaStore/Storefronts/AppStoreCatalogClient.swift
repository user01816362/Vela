import Foundation
import VelaCore

/// Region-scoped Apple iTunes Search & Lookup API client for App Store catalog discovery.
/// Strictly validates every returned external URL with `EndpointValidator.validateExternalHTTPS`
/// and never claims ownership or direct IPA acquisition for App Store listings.
public actor AppStoreCatalogClient {
    private let transport: any StoreHTTPDataTransport

    public init(transport: any StoreHTTPDataTransport = URLSessionStoreHTTPDataTransport()) {
        self.transport = transport
    }

    /// Searches Apple's iTunes Search API for iPhone and iPad software in the specified storefront region.
    public func search(
        query: String,
        regionCode: String,
        limit: Int = 25
    ) async throws -> [AppStoreCatalogItem] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return [] }

        let normalizedRegion = Self.normalizeRegionCode(regionCode)
        let clampedLimit = min(200, max(1, limit))

        var components = URLComponents()
        components.scheme = "https"
        components.host = "itunes.apple.com"
        components.path = "/search"
        components.queryItems = [
            URLQueryItem(name: "term", value: trimmedQuery),
            URLQueryItem(name: "country", value: normalizedRegion.lowercased()),
            URLQueryItem(name: "media", value: "software"),
            URLQueryItem(name: "entity", value: "software,iPadSoftware"),
            URLQueryItem(name: "limit", value: String(clampedLimit)),
        ]

        guard let url = components.url else {
            throw VelaError.networkBlocked(
                stage: "appstore_search",
                summary: "Could not build a valid App Store search URL.",
                code: "ITUNES_SEARCH_URL_INVALID"
            )
        }
        let items = try await performCatalogRequest(url: url, regionCode: normalizedRegion, stage: "appstore_search")
        return Self.deduplicateByTrackID(items)
    }

    /// Looks up a single App Store listing by bundle identifier in the specified storefront region.
    public func lookup(
        bundleIdentifier: String,
        regionCode: String
    ) async throws -> AppStoreCatalogItem? {
        let trimmedBundleID = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBundleID.isEmpty else { return nil }

        let normalizedRegion = Self.normalizeRegionCode(regionCode)

        var components = URLComponents()
        components.scheme = "https"
        components.host = "itunes.apple.com"
        components.path = "/lookup"
        components.queryItems = [
            URLQueryItem(name: "bundleId", value: trimmedBundleID),
            URLQueryItem(name: "country", value: normalizedRegion.lowercased()),
        ]

        guard let url = components.url else {
            throw VelaError.networkBlocked(
                stage: "appstore_lookup",
                summary: "Could not build a valid App Store lookup URL.",
                code: "ITUNES_LOOKUP_URL_INVALID"
            )
        }
        let items = try await performCatalogRequest(url: url, regionCode: normalizedRegion, stage: "appstore_lookup")
        if let exact = items.first(where: { $0.bundleIdentifier.caseInsensitiveCompare(trimmedBundleID) == .orderedSame }) {
            return exact
        }
        return items.first
    }

    private func performCatalogRequest(
        url: URL,
        regionCode: String,
        stage: String
    ) async throws -> [AppStoreCatalogItem] {
        let validated = try EndpointValidator.validateExternalHTTPS(url)
        var request = URLRequest(url: validated.url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false

        let (data, response) = try await transport.data(for: request)
        guard (200...299).contains(response.statusCode) else {
            throw VelaError.networkBlocked(
                stage: stage,
                summary: "App Store catalog returned HTTP \(response.statusCode).",
                code: "ITUNES_HTTP_\(response.statusCode)"
            )
        }

        let decoded: RawITunesSearchResponse
        do {
            decoded = try JSONDecoder().decode(RawITunesSearchResponse.self, from: data)
        } catch {
            throw VelaError.archiveUnsafe(
                stage: stage,
                summary: "App Store catalog returned unreadable JSON.",
                code: "ITUNES_INVALID_JSON"
            )
        }

        return (decoded.results ?? []).compactMap { raw in
            Self.mapCatalogItem(raw, regionCode: regionCode)
        }
    }

    private static func mapCatalogItem(
        _ raw: RawITunesSoftwareItem,
        regionCode: String
    ) -> AppStoreCatalogItem? {
        if let kind = raw.kind?.lowercased(),
           kind != "software" && kind != "ipad-software" {
            return nil
        }

        guard let trackID = raw.trackId,
              let bundleID = raw.bundleId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleID.isEmpty,
              let name = raw.trackName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return nil
        }

        let developer = raw.artistName?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? raw.sellerName?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "Unknown Developer"
        let version = raw.version?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedVersion = version.flatMap { $0.isEmpty ? nil : $0 } ?? "1.0"

        let validatedStoreURL = validateHTTPSString(raw.trackViewUrl) ?? ""
        let validatedArtwork = validateHTTPSString(raw.artworkUrl512)
            ?? validateHTTPSString(raw.artworkUrl100)
            ?? validateHTTPSString(raw.artworkUrl60)
        let validatedScreenshots = validateHTTPSList(raw.screenshotUrls ?? [])
        let validatedIPadScreenshots = validateHTTPSList(raw.ipadScreenshotUrls ?? [])

        return AppStoreCatalogItem(
            trackID: trackID,
            bundleIdentifier: bundleID,
            name: name,
            developerName: developer.isEmpty ? "Unknown Developer" : developer,
            version: resolvedVersion,
            releaseNotes: raw.releaseNotes,
            descriptionText: raw.description,
            primaryGenre: raw.primaryGenreName,
            averageUserRating: raw.averageUserRating ?? raw.averageUserRatingForCurrentVersion,
            userRatingCount: raw.userRatingCount ?? raw.userRatingCountForCurrentVersion,
            formattedPrice: raw.formattedPrice,
            artworkURLString: validatedArtwork,
            screenshotURLs: validatedScreenshots,
            ipadScreenshotURLs: validatedIPadScreenshots,
            storeURLString: validatedStoreURL,
            regionCode: regionCode,
            minimumOSVersion: raw.minimumOsVersion,
            fileSizeBytes: raw.fileSizeBytes
        )
    }

    private static func normalizeRegionCode(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let letters = trimmed.unicodeScalars.filter { $0.value >= 65 && $0.value <= 90 }
        guard letters.count == 2 else { return "US" }
        return String(String.UnicodeScalarView(letters))
    }

    private static func validateHTTPSString(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let validated = try? EndpointValidator.validateExternalHTTPS(url) else {
            return nil
        }
        return validated.url.absoluteString
    }

    private static func validateHTTPSList(_ rawList: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in rawList {
            if let valid = validateHTTPSString(entry), seen.insert(valid).inserted {
                result.append(valid)
            }
        }
        return result
    }

    private static func deduplicateByTrackID(_ items: [AppStoreCatalogItem]) -> [AppStoreCatalogItem] {
        var seen: Set<Int> = []
        var ordered: [AppStoreCatalogItem] = []
        ordered.reserveCapacity(items.count)
        for item in items where seen.insert(item.trackID).inserted {
            ordered.append(item)
        }
        return ordered
    }
}

private struct RawITunesSearchResponse: Decodable {
    let resultCount: Int?
    let results: [RawITunesSoftwareItem]?
}

private struct RawITunesSoftwareItem: Decodable {
    let kind: String?
    let trackId: Int?
    let bundleId: String?
    let trackName: String?
    let artistName: String?
    let sellerName: String?
    let version: String?
    let releaseNotes: String?
    let description: String?
    let primaryGenreName: String?
    let averageUserRating: Double?
    let averageUserRatingForCurrentVersion: Double?
    let userRatingCount: Int?
    let userRatingCountForCurrentVersion: Int?
    let formattedPrice: String?
    let artworkUrl512: String?
    let artworkUrl100: String?
    let artworkUrl60: String?
    let screenshotUrls: [String]?
    let ipadScreenshotUrls: [String]?
    let trackViewUrl: String?
    let minimumOsVersion: String?
    let fileSizeBytes: Int64?

    private enum CodingKeys: String, CodingKey {
        case kind, trackId, bundleId, trackName, artistName, sellerName, version
        case releaseNotes, description, primaryGenreName, averageUserRating
        case averageUserRatingForCurrentVersion, userRatingCount
        case userRatingCountForCurrentVersion, formattedPrice, artworkUrl512
        case artworkUrl100, artworkUrl60, screenshotUrls, ipadScreenshotUrls
        case trackViewUrl, minimumOsVersion, fileSizeBytes
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        trackId = try c.decodeIfPresent(Int.self, forKey: .trackId)
        bundleId = try c.decodeIfPresent(String.self, forKey: .bundleId)
        trackName = try c.decodeIfPresent(String.self, forKey: .trackName)
        artistName = try c.decodeIfPresent(String.self, forKey: .artistName)
        sellerName = try c.decodeIfPresent(String.self, forKey: .sellerName)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        releaseNotes = try c.decodeIfPresent(String.self, forKey: .releaseNotes)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        primaryGenreName = try c.decodeIfPresent(String.self, forKey: .primaryGenreName)
        averageUserRating = try c.decodeIfPresent(Double.self, forKey: .averageUserRating)
        averageUserRatingForCurrentVersion = try c.decodeIfPresent(
            Double.self,
            forKey: .averageUserRatingForCurrentVersion
        )
        userRatingCount = try c.decodeIfPresent(Int.self, forKey: .userRatingCount)
        userRatingCountForCurrentVersion = try c.decodeIfPresent(
            Int.self,
            forKey: .userRatingCountForCurrentVersion
        )
        formattedPrice = try c.decodeIfPresent(String.self, forKey: .formattedPrice)
        artworkUrl512 = try c.decodeIfPresent(String.self, forKey: .artworkUrl512)
        artworkUrl100 = try c.decodeIfPresent(String.self, forKey: .artworkUrl100)
        artworkUrl60 = try c.decodeIfPresent(String.self, forKey: .artworkUrl60)
        screenshotUrls = try? c.decodeIfPresent([String].self, forKey: .screenshotUrls)
        ipadScreenshotUrls = try? c.decodeIfPresent([String].self, forKey: .ipadScreenshotUrls)
        trackViewUrl = try c.decodeIfPresent(String.self, forKey: .trackViewUrl)
        minimumOsVersion = try c.decodeIfPresent(String.self, forKey: .minimumOsVersion)
        if let asInt = try? c.decodeIfPresent(Int64.self, forKey: .fileSizeBytes) {
            fileSizeBytes = asInt
        } else if let asString = try? c.decodeIfPresent(String.self, forKey: .fileSizeBytes) {
            fileSizeBytes = Int64(asString)
        } else {
            fileSizeBytes = nil
        }
    }
}
