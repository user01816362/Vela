import Foundation
import VelaCore

public enum AcquisitionSourceKind: Sendable, Codable, Hashable {
    case altSourceHTTPS(downloadURL: URL, expectedSHA256: String?, sourceDomain: String)
    case authorizedOwnedBuild(downloadURL: URL, expectedSHA256: String?, sourceDomain: String)
    case appleAppStoreCatalog(appStoreURL: URL, isFairPlayEncrypted: Bool, ownershipVerified: Bool)
    case testFlightCatalog(betaURL: URL, isFairPlayEncrypted: Bool, ownershipVerified: Bool)
}

public struct AcquisitionCandidate: Sendable, Codable, Hashable {
    public let bundleIdentifier: String
    public let displayName: String
    public let version: AppVersionDescriptor
    public let sourceKind: AcquisitionSourceKind

    public init(
        bundleIdentifier: String,
        displayName: String,
        version: AppVersionDescriptor,
        sourceKind: AcquisitionSourceKind
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.sourceKind = sourceKind
    }
}

public enum AcquisitionRouteDecision: Sendable, Codable, Hashable {
    case directAuthorizedDownload(
        url: URL,
        expectedDigest: String?,
        sourceDomain: String,
        evidenceStatus: FeatureEvidenceStatus
    )
    case handoffToAppStore(
        appStoreURL: URL,
        actionLabel: String,
        evidenceStatus: FeatureEvidenceStatus,
        explanation: String
    )
    case handoffToTestFlight(
        betaURL: URL,
        actionLabel: String,
        evidenceStatus: FeatureEvidenceStatus,
        explanation: String
    )
    case blocked(
        error: VelaError,
        evidenceStatus: FeatureEvidenceStatus
    )

    /// Explicitly `true` ONLY for direct authorized IPA downloads — NEVER for App Store or TestFlight handoffs.
    public var isDirectDownload: Bool {
        if case .directAuthorizedDownload = self {
            return true
        }
        return false
    }

    public var isHandoff: Bool {
        switch self {
        case .handoffToAppStore, .handoffToTestFlight:
            return true
        case .directAuthorizedDownload, .blocked:
            return false
        }
    }
}

public struct VersionHistoryEntry: Sendable, Codable, Hashable {
    public let marketingVersion: String
    public let buildNumber: String?
    public let releaseDate: Date?
    public let sourceDomain: String?
    public let sizeBytes: Int64?

    public init(
        marketingVersion: String,
        buildNumber: String? = nil,
        releaseDate: Date? = nil,
        sourceDomain: String? = nil,
        sizeBytes: Int64? = nil
    ) {
        self.marketingVersion = marketingVersion
        self.buildNumber = buildNumber?.isEmpty == true ? nil : buildNumber
        self.releaseDate = releaseDate
        self.sourceDomain = sourceDomain?.lowercased()
        self.sizeBytes = sizeBytes
    }
}

public struct VersionDayBucket: Sendable, Codable, Hashable {
    public let dayKey: String
    public let entries: [VersionHistoryEntry]

    public init(dayKey: String, entries: [VersionHistoryEntry]) {
        self.dayKey = dayKey
        self.entries = entries
    }
}

/// Honest representation of version history, surfacing incomplete date metadata
/// as `"Showing 8 versions · Retry missing dates"` instead of `"No older versions"` (P4).
public struct VersionHistoryResult: Sendable, Codable, Hashable {
    public let entries: [VersionHistoryEntry]
    public let isIncomplete: Bool
    public let missingDateCount: Int
    public let calendarTimeZoneIdentifier: String

    public init(
        entries: [VersionHistoryEntry],
        isIncomplete: Bool,
        missingDateCount: Int,
        calendarTimeZoneIdentifier: String = TimeZone.current.identifier
    ) {
        self.entries = entries
        self.isIncomplete = isIncomplete
        self.missingDateCount = max(0, missingDateCount)
        self.calendarTimeZoneIdentifier = calendarTimeZoneIdentifier
    }

    public var statusSummary: String {
        if entries.isEmpty {
            return isIncomplete
                ? "Showing 0 versions · Retry missing dates"
                : "No version history available from this source"
        }
        let versionWord = entries.count == 1 ? "version" : "versions"
        if isIncomplete || missingDateCount > 0 {
            return "Showing \(entries.count) \(versionWord) · Retry missing dates"
        }
        return "Showing \(entries.count) \(versionWord)"
    }

    /// Groups releases by local calendar day boundaries (handling midnight rollovers accurately)
    /// and places entries with unknown dates in a dedicated `"unknown"` bucket (P4).
    public func groupedByLocalDay(timeZone: TimeZone? = nil) -> [VersionDayBucket] {
        let resolvedTZ = timeZone ?? TimeZone(identifier: calendarTimeZoneIdentifier) ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = resolvedTZ

        var datedOrder: [String] = []
        var grouped: [String: [VersionHistoryEntry]] = [:]
        var unknownEntries: [VersionHistoryEntry] = []

        for entry in entries {
            guard let date = entry.releaseDate else {
                unknownEntries.append(entry)
                continue
            }
            let comps = calendar.dateComponents([.year, .month, .day], from: date)
            let year = comps.year ?? 0
            let month = comps.month ?? 0
            let day = comps.day ?? 0
            let key = String(format: "%04d-%02d-%02d", year, month, day)
            if grouped[key] == nil {
                datedOrder.append(key)
            }
            grouped[key, default: []].append(entry)
        }

        var buckets = datedOrder.map { key in
            VersionDayBucket(dayKey: key, entries: grouped[key] ?? [])
        }
        if !unknownEntries.isEmpty {
            buckets.append(VersionDayBucket(dayKey: "unknown", entries: unknownEntries))
        }
        return buckets
    }
}

/// Pure resolver separating catalog discovery, ownership status, authorized retrieval,
/// and App Store / TestFlight handoffs without ever promising DRM removal or fake downloads.
public enum AcquisitionRouteResolver: Sendable {
    public static func resolve(_ candidate: AcquisitionCandidate) -> AcquisitionRouteDecision {
        switch candidate.sourceKind {
        case .altSourceHTTPS(let downloadURL, let expectedSHA256, let sourceDomain),
             .authorizedOwnedBuild(let downloadURL, let expectedSHA256, let sourceDomain):
            do {
                let validated = try EndpointValidator.validateExternalHTTPS(downloadURL)
                return .directAuthorizedDownload(
                    url: validated.url,
                    expectedDigest: expectedSHA256?.lowercased(),
                    sourceDomain: sourceDomain.isEmpty ? validated.host : sourceDomain.lowercased(),
                    evidenceStatus: .verified
                )
            } catch let error as VelaError {
                return .blocked(error: error, evidenceStatus: .blocked)
            } catch {
                return .blocked(
                    error: VelaError.networkBlocked(
                        stage: "acquisition_resolve",
                        summary: "Download URL failed HTTPS safety validation.",
                        code: "ACQUISITION_UNSAFE_URL"
                    ),
                    evidenceStatus: .blocked
                )
            }

        case .appleAppStoreCatalog(let appStoreURL, let isFairPlayEncrypted, let ownershipVerified):
            guard (try? EndpointValidator.validateExternalHTTPS(appStoreURL)) != nil else {
                return .blocked(
                    error: VelaError.networkBlocked(
                        stage: "acquisition_resolve",
                        summary: "App Store link failed HTTPS validation.",
                        code: "APP_STORE_URL_INVALID"
                    ),
                    evidenceStatus: .blocked
                )
            }
            let explanation: String
            if isFairPlayEncrypted {
                explanation = "App Store binaries are FairPlay-encrypted and cannot be downloaded or re-signed inside Vela. Open in the App Store to install directly."
            } else if !ownershipVerified {
                explanation = "Catalog availability does not prove Apple Account purchase ownership or authorize direct IPA retrieval. Open in the App Store instead."
            } else {
                explanation = "Direct authorized IPA retrieval for Apple App Store purchases is unavailable on this route. Open in the App Store to install."
            }
            return .handoffToAppStore(
                appStoreURL: appStoreURL,
                actionLabel: "Open in App Store",
                evidenceStatus: .blocked,
                explanation: explanation
            )

        case .testFlightCatalog(let betaURL, let isFairPlayEncrypted, let ownershipVerified):
            guard (try? EndpointValidator.validateExternalHTTPS(betaURL)) != nil else {
                return .blocked(
                    error: VelaError.networkBlocked(
                        stage: "acquisition_resolve",
                        summary: "TestFlight link failed HTTPS validation.",
                        code: "TESTFLIGHT_URL_INVALID"
                    ),
                    evidenceStatus: .blocked
                )
            }
            let explanation: String
            if isFairPlayEncrypted {
                explanation = "TestFlight builds are protected by FairPlay encryption and cannot be re-signed by Vela. Open in TestFlight to install."
            } else if !ownershipVerified {
                explanation = "TestFlight beta access is not verified for direct IPA download. Open in TestFlight to join or install."
            } else {
                explanation = "Direct TestFlight IPA retrieval is blocked on this route. Open in TestFlight to install."
            }
            return .handoffToTestFlight(
                betaURL: betaURL,
                actionLabel: "Open in TestFlight",
                evidenceStatus: .blocked,
                explanation: explanation
            )
        }
    }

    /// Normalizes out-of-order version responses, separates known dates from missing dates,
    /// and marks incomplete histories honestly (P4).
    public static func buildVersionHistory(
        from rawEntries: [VersionHistoryEntry],
        expectedTotalCount: Int? = nil,
        timeZone: TimeZone = .current
    ) -> VersionHistoryResult {
        let sorted = rawEntries.sorted { lhs, rhs in
            switch (lhs.releaseDate, rhs.releaseDate) {
            case (let ld?, let rd?) where ld != rd:
                return ld > rd
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                let versionCompare = SourceTrustEvaluator.compareSemanticVersion(
                    lhs.marketingVersion,
                    rhs.marketingVersion
                )
                if versionCompare != .orderedSame {
                    return versionCompare == .orderedDescending
                }
                return (lhs.buildNumber ?? "") > (rhs.buildNumber ?? "")
            }
        }

        let missingDates = sorted.filter { $0.releaseDate == nil }.count
        let fewerThanExpected = expectedTotalCount.map { sorted.count < $0 } ?? false
        let incomplete = missingDates > 0 || fewerThanExpected

        return VersionHistoryResult(
            entries: sorted,
            isIncomplete: incomplete,
            missingDateCount: missingDates,
            calendarTimeZoneIdentifier: timeZone.identifier
        )
    }
}
