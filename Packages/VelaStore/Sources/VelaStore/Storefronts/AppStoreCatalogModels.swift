import Foundation
import VelaCore

/// Represents an Apple App Store catalog entry returned by the iTunes Search/Lookup API.
/// Catalog visibility NEVER proves Apple Account ownership or enables direct FairPlay IPA downloads.
public struct AppStoreCatalogItem: Sendable, Codable, Hashable, Identifiable {
    public var id: Int { trackID }

    public let trackID: Int
    public let bundleIdentifier: String
    public let name: String
    public let developerName: String
    public let version: String
    public let releaseNotes: String?
    public let descriptionText: String?
    public let primaryGenre: String?
    public let averageUserRating: Double?
    public let userRatingCount: Int?
    public let formattedPrice: String?
    public let artworkURLString: String?
    public let screenshotURLs: [String]
    public let ipadScreenshotURLs: [String]
    public let storeURLString: String
    public let regionCode: String
    public let minimumOSVersion: String?
    public let fileSizeBytes: Int64?

    public init(
        trackID: Int,
        bundleIdentifier: String,
        name: String,
        developerName: String,
        version: String,
        releaseNotes: String? = nil,
        descriptionText: String? = nil,
        primaryGenre: String? = nil,
        averageUserRating: Double? = nil,
        userRatingCount: Int? = nil,
        formattedPrice: String? = nil,
        artworkURLString: String? = nil,
        screenshotURLs: [String] = [],
        ipadScreenshotURLs: [String] = [],
        storeURLString: String,
        regionCode: String,
        minimumOSVersion: String? = nil,
        fileSizeBytes: Int64? = nil
    ) {
        self.trackID = trackID
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.developerName = developerName
        self.version = version
        self.releaseNotes = releaseNotes
        self.descriptionText = descriptionText
        self.primaryGenre = primaryGenre
        self.averageUserRating = averageUserRating
        self.userRatingCount = userRatingCount
        self.formattedPrice = formattedPrice
        self.artworkURLString = artworkURLString
        self.screenshotURLs = screenshotURLs
        self.ipadScreenshotURLs = ipadScreenshotURLs
        self.storeURLString = storeURLString
        self.regionCode = regionCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.minimumOSVersion = minimumOSVersion
        self.fileSizeBytes = fileSizeBytes
    }

    public var storeURL: URL? {
        guard !storeURLString.isEmpty,
              let url = URL(string: storeURLString),
              let validated = try? EndpointValidator.validateExternalHTTPS(url) else {
            return nil
        }
        return validated.url
    }

    public var artworkURL: URL? {
        guard let artworkURLString,
              !artworkURLString.isEmpty,
              let url = URL(string: artworkURLString),
              let validated = try? EndpointValidator.validateExternalHTTPS(url) else {
            return nil
        }
        return validated.url
    }

    public var allScreenshotURLs: [String] {
        var seen: Set<String> = []
        var combined: [String] = []
        for raw in screenshotURLs + ipadScreenshotURLs where seen.insert(raw).inserted {
            combined.append(raw)
        }
        return combined
    }

    /// Converts this catalog item into an `AcquisitionCandidate` marked FairPlay-encrypted
    /// with unverified ownership so `AcquisitionRouteResolver` always produces an honest
    /// `"Open in App Store"` handoff rather than promising a direct IPA download.
    public var acquisitionCandidate: AcquisitionCandidate? {
        guard let url = storeURL else { return nil }
        return AcquisitionCandidate(
            bundleIdentifier: bundleIdentifier,
            displayName: name,
            version: AppVersionDescriptor(
                marketingVersion: version,
                minimumOSVersion: minimumOSVersion,
                sizeBytes: fileSizeBytes,
                releaseChannel: "appstore",
                releaseNotes: releaseNotes
            ),
            sourceKind: .appleAppStoreCatalog(
                appStoreURL: url,
                isFairPlayEncrypted: true,
                ownershipVerified: false
            )
        )
    }

    public func resolveAcquisitionRoute() -> AcquisitionRouteDecision {
        guard let candidate = acquisitionCandidate else {
            return .blocked(
                error: VelaError.networkBlocked(
                    stage: "acquisition_resolve",
                    summary: "App Store link failed HTTPS validation.",
                    code: "APP_STORE_URL_INVALID"
                ),
                evidenceStatus: .blocked
            )
        }
        return AcquisitionRouteResolver.resolve(candidate)
    }

    public func asSearchResultItem() -> StoreSearchResultItem {
        StoreSearchResultItem(
            id: "appstore-\(regionCode)-\(trackID)",
            bundleIdentifier: bundleIdentifier,
            title: name,
            publisherName: developerName,
            regionCode: regionCode,
            sourceID: "apple-app-store",
            ownershipVerified: false
        )
    }
}

/// Transport abstraction for HTTPS store catalog requests, enabling deterministic mock tests.
public protocol StoreHTTPDataTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}
